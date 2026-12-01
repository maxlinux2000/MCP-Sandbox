#!/usr/bin/env python3
"""Puente MCP (Streamable HTTP) hacia el contenedor Docker 'sandbox'.

Todas las operaciones de archivos se hacen DENTRO del contenedor mediante
'docker exec', de modo que el servidor nunca toca el sistema de archivos del host
(evita ataques por symlinks en el workspace compartido).
"""
import hmac
import os
import subprocess

from mcp.server.fastmcp import FastMCP

CONTAINER = os.environ.get("SANDBOX_CONTAINER", "sandbox")
HOST = "127.0.0.1"
PORT = 8095
WORKSPACE = "/workspace"

DEFAULT_TIMEOUT = 120    # segundos por comando
MAX_TIMEOUT = 900
MAX_OUTPUT = 20_000      # caracteres devueltos al modelo por stream
MAX_READ = 200_000       # caracteres al leer un archivo
MAX_WRITE = 1_000_000    # bytes al escribir un archivo
MAX_LIST = 500           # archivos listados

# La protección anti DNS-rebinding de la librería rechaza el Origin de las extensiones del
# navegador (moz-extension://<uuid>, chrome-extension://<id>), que es el que usa Page Assist.
# Una página web nunca puede enviar un Origin con esquema de extensión, así que se aceptan;
# el resto de comprobaciones (Host, Origin web) siguen activas.
from mcp.server import transport_security as _ts  # noqa: E402

_orig_validate_origin = _ts.TransportSecurityMiddleware._validate_origin


def _validate_origin_allow_extensions(self, origin):
    if origin and origin.startswith(("moz-extension://", "chrome-extension://")):
        return True
    return _orig_validate_origin(self, origin)


_ts.TransportSecurityMiddleware._validate_origin = _validate_origin_allow_extensions

mcp = FastMCP("Docker Sandbox Bridge", host=HOST, port=PORT)


# ---------------------------------------------------------------- utilidades
def _truncate(text: str, limit: int = MAX_OUTPUT) -> str:
    """Recorta salidas largas conservando el principio y, sobre todo, el final."""
    if len(text) <= limit:
        return text
    head = limit // 4
    tail = limit - head
    omitted = len(text) - limit
    return f"{text[:head]}\n...[{omitted} characters omitted]...\n{text[-tail:]}"


def _docker_exec(cmd: list[str], timeout: float, stdin: str | None = None) -> subprocess.CompletedProcess:
    args = ["docker", "exec"]
    if stdin is not None:
        args.append("-i")
    args += ["-w", WORKSPACE, CONTAINER, *cmd]
    kwargs = {"input": stdin} if stdin is not None else {"stdin": subprocess.DEVNULL}
    return subprocess.run(
        args, capture_output=True, text=True, errors="replace", timeout=timeout, **kwargs
    )


def _abs_path(filepath: str) -> str:
    """Rutas relativas se interpretan respecto a /workspace."""
    return filepath if filepath.startswith("/") else f"{WORKSPACE}/{filepath}"


# ------------------------------------------------------------------ tools
@mcp.tool()
def run_in_sandbox(command: str, timeout: int = DEFAULT_TIMEOUT) -> str:
    """Run a bash command inside the Debian 12 Docker sandbox (runs as root, has internet
    access, cannot reach the local network). The working directory is /workspace, which is
    persistent. You can use apt-get, pip, npm, git, etc. directly (no sudo needed).
    Commands are killed after `timeout` seconds (default 120, max 900). For long-running
    processes (servers), run them in the background with all output redirected, e.g.
    `nohup python3 app.py > /workspace/app.log 2>&1 &`, otherwise the call will hang."""
    try:
        timeout = max(1, min(int(timeout), MAX_TIMEOUT))
        # 'timeout' dentro del contenedor mata el proceso de verdad (no solo el cliente docker)
        r = _docker_exec(
            ["timeout", "-k", "5", str(timeout), "bash", "-c", "umask 000\n" + command],
            timeout + 20,
        )
    except subprocess.TimeoutExpired:
        return "Error: the docker client did not return in time."
    except FileNotFoundError:
        return "Error: 'docker' CLI not found on the host."
    except Exception as e:  # noqa: BLE001
        return f"Error running command in sandbox: {e}"

    out = f"STDOUT:\n{_truncate(r.stdout)}\nSTDERR:\n{_truncate(r.stderr)}"
    if r.returncode == 124:
        out += f"\n[Timeout: command killed after {timeout}s]"
    elif r.returncode != 0:
        out += f"\n[Exit code: {r.returncode}]"
    return out


@mcp.tool()
def list_workspace_files() -> str:
    """List files in the persistent /workspace directory (with sizes). Skips .git,
    node_modules, venv and __pycache__ directories."""
    script = (
        "find /workspace \\( -name node_modules -o -name .git -o -name __pycache__ "
        "-o -name venv -o -name .venv \\) -prune -o -type f -printf '%P\\t%s\\n' "
        f"| sort | head -n {MAX_LIST + 1}"
    )
    try:
        r = _docker_exec(["bash", "-c", script], 30)
    except Exception as e:  # noqa: BLE001
        return f"Error listing files: {e}"
    if r.returncode != 0:
        return f"Error listing files: {r.stderr.strip()}"
    lines = [l for l in r.stdout.splitlines() if l]
    if not lines:
        return "/workspace is empty."
    more = len(lines) > MAX_LIST
    rows = [f"{name} ({size} bytes)" for name, _, size in (l.partition("\t") for l in lines[:MAX_LIST])]
    return "Files in /workspace:\n" + "\n".join(rows) + (f"\n[list truncated at {MAX_LIST}]" if more else "")


_READ_SCRIPT = r'''
p=$(realpath -m -- "$1")
case "$p" in /workspace|/workspace/*) ;; *) echo "Access denied: outside /workspace" >&2; exit 4;; esac
[ -f "$p" ] || { echo "Not a regular file: $p" >&2; exit 5; }
head -c "$2" -- "$p"
'''


@mcp.tool()
def read_sandbox_file(filepath: str) -> str:
    """Read a text file from /workspace (relative paths are relative to /workspace)."""
    try:
        r = _docker_exec(["bash", "-c", _READ_SCRIPT, "_", _abs_path(filepath), str(MAX_READ + 1)], 30)
    except Exception as e:  # noqa: BLE001
        return f"Error reading file: {e}"
    if r.returncode != 0:
        return f"Error reading file: {r.stderr.strip() or f'exit code {r.returncode}'}"
    if len(r.stdout) > MAX_READ:
        return r.stdout[:MAX_READ] + f"\n[file truncated at {MAX_READ} characters]"
    return r.stdout


_WRITE_SCRIPT = r'''
umask 000
p=$(realpath -m -- "$1")
case "$p" in /workspace/*) ;; *) echo "Access denied: outside /workspace" >&2; exit 4;; esac
mkdir -p -- "$(dirname -- "$p")" || exit 6
if [ "$2" = "1" ]; then cat >> "$p"; else cat > "$p"; fi
'''


@mcp.tool()
def write_sandbox_file(filepath: str, content: str, append: bool = False) -> str:
    """Write (or append to) a text file inside /workspace, creating parent directories.
    Prefer this over shell heredocs for source code. Relative paths are relative to /workspace."""
    size = len(content.encode("utf-8"))
    if size > MAX_WRITE:
        return f"Error: content too large ({size} bytes, max {MAX_WRITE})."
    try:
        r = _docker_exec(
            ["bash", "-c", _WRITE_SCRIPT, "_", _abs_path(filepath), "1" if append else "0"],
            30,
            stdin=content,
        )
    except Exception as e:  # noqa: BLE001
        return f"Error writing file: {e}"
    if r.returncode != 0:
        return f"Error writing file: {r.stderr.strip() or f'exit code {r.returncode}'}"
    return f"{'Appended' if append else 'Wrote'} {size} bytes to {_abs_path(filepath)}"


# ------------------------------------------------------------ autenticación
class _BearerAuth:
    """Middleware ASGI mínimo: exige 'Authorization: Bearer <token>'."""

    def __init__(self, app, token: str):
        self.app = app
        self.expected = f"Bearer {token}".encode()

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http":
            supplied = dict(scope["headers"]).get(b"authorization", b"")
            if not hmac.compare_digest(supplied, self.expected):
                await send({"type": "http.response.start", "status": 401,
                            "headers": [(b"content-type", b"text/plain"), (b"www-authenticate", b"Bearer")]})
                await send({"type": "http.response.body", "body": b"Unauthorized"})
                return
        await self.app(scope, receive, send)


def main() -> None:
    token = os.environ.get("MCP_TOKEN", "").strip()
    if not token:
        mcp.run(transport="streamable-http")
        return
    import uvicorn
    uvicorn.run(_BearerAuth(mcp.streamable_http_app(), token), host=HOST, port=PORT, log_level="info")


if __name__ == "__main__":
    main()
