"""MCP server with the shell and file tools of Turnstone.

It runs in its own pod (sandbox.yaml), which holds no secrets. The shell runs
as the same user as this server, so nothing in this pod is protected from it.
"""

import asyncio
import os
import signal
import tempfile
from contextlib import contextmanager
from pathlib import Path

from mcp.server.mcpserver import Image, MCPServer
from mcp.server.mcpserver.exceptions import ToolError

# Turnstone stops waiting for an MCP tool after 120 seconds (its setting
# tools.timeout), so a command must end before that.
MAX_TIMEOUT = 110
MAX_OUTPUT = 200_000
MAX_IMAGE = 4 * 1024 * 1024
IMAGES = {b"\x89PNG": "png", b"\xff\xd8\xff": "jpeg", b"RIFF": "webp"}

mcp = MCPServer(
    "sandbox",
    instructions="Shell and file tools. They run in a sandbox without secrets. "
    "The persistent working directory is /workspace.",
)


def clip(data: bytes) -> str:
    """Keep the start and the end of a long output."""
    if len(data) > MAX_OUTPUT:
        half = MAX_OUTPUT // 2
        cut = f"\n... ({len(data) - 2 * half} bytes cut) ...\n".encode()
        data = data[:half] + cut + data[-half:]
    return data.decode(errors="replace")


@contextmanager
def errors_to_model():
    """Show the agent why a file tool failed. Other errors stay in the log."""
    try:
        yield
    except (OSError, ValueError) as exc:
        raise ToolError(str(exc)) from exc


async def run(args: list[str], timeout: int) -> tuple[int | None, str]:
    """Run a command. The exit code is None after a timeout.

    The output goes to a file, not to a pipe: a process that the command leaves
    in the background keeps a pipe open, and the call would never end.
    """
    with tempfile.TemporaryFile() as out:
        proc = await asyncio.create_subprocess_exec(
            *args,
            stdin=asyncio.subprocess.DEVNULL,
            stdout=out,
            stderr=asyncio.subprocess.STDOUT,
            start_new_session=True,
        )
        code = None
        try:
            code = await asyncio.wait_for(proc.wait(), timeout)
        finally:
            # A timeout, or a call that Turnstone cancels
            if code is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                await proc.wait()
        size = out.seek(0, os.SEEK_END)
        out.seek(0)
        if size <= 2 * MAX_OUTPUT:
            return code, clip(out.read())
        head = out.read(MAX_OUTPUT // 2)
        out.seek(-(MAX_OUTPUT // 2), os.SEEK_END)
        cut = f"\n... ({size - MAX_OUTPUT} bytes cut) ...\n"
        return code, head.decode(errors="replace") + cut + out.read().decode(errors="replace")


@mcp.tool(structured_output=False)
async def bash(command: str, timeout: int = MAX_TIMEOUT) -> str:
    """Run a bash command in /workspace and return its output (stdout and stderr).

    Use it for git, tests, scripts and other commands. The timeout is in
    seconds, at most 110. For a longer command or a server, start it in the
    background and send its output to a file: `cmd > /tmp/cmd.log 2>&1 &`. It
    keeps running after the call. Read the file later, and stop it with kill.
    """
    timeout = max(1, min(timeout, MAX_TIMEOUT))
    try:
        code, output = await run(["bash", "-o", "pipefail", "-c", command], timeout)
    except TimeoutError:
        return f"The command was stopped after {timeout} seconds."
    if code != 0:
        return f"{output}\n[exit code {code}]"
    return output or "(no output)"


@mcp.tool(structured_output=False)
async def search(query: str, path: str = ".") -> str:
    """Search file contents with a regular expression (ripgrep).

    Returns the matching lines with their file and line number.
    """
    args = ["rg", "--line-number", "--with-filename", "--no-heading", "--max-columns=500"]
    try:
        code, output = await run([*args, "--regexp", query, "--", path], 60)
    except TimeoutError:
        return "The search was stopped after 60 seconds. Use a smaller path."
    return "No matches." if code == 1 and not output else output


@mcp.tool(structured_output=False)
@errors_to_model()
def read_file(path: str, offset: int = 1, limit: int = 2000) -> str | Image:
    """Read a text file with line numbers, or look at a PNG, JPEG or WebP image.

    offset is the first line (from 1), limit is the number of lines.
    """
    file = Path(path).expanduser()
    with file.open("rb") as handle:
        magic = handle.read(4)
    for prefix, kind in IMAGES.items():
        if magic.startswith(prefix):
            if file.stat().st_size > MAX_IMAGE:
                raise ValueError("The image is larger than 4 MB.")
            return Image(data=file.read_bytes(), format=kind)
    offset = max(1, offset)
    lines = []
    with file.open(encoding="utf-8", errors="replace") as handle:
        for number, line in enumerate(handle, 1):
            if number >= offset + limit:
                lines.append("... (more lines, use offset)")
                break
            if number >= offset:
                lines.append(f"{number}\t{line.rstrip()}")
    return clip("\n".join(lines).encode())


@mcp.tool(structured_output=False)
@errors_to_model()
def write_file(path: str, content: str, append: bool = False) -> str:
    """Create or replace a file, or add to its end with append."""
    file = Path(path).expanduser()
    file.parent.mkdir(parents=True, exist_ok=True)
    with file.open("a" if append else "w", encoding="utf-8") as handle:
        handle.write(content)
    return f"Wrote {len(content)} characters to {file}."


@mcp.tool(structured_output=False)
@errors_to_model()
def edit_file(path: str, old_string: str, new_string: str, replace_all: bool = False) -> str:
    """Replace an exact text in a file. Read the file first.

    The text must occur exactly once, unless replace_all is true.
    """
    file = Path(path).expanduser()
    text = file.read_text(encoding="utf-8")
    count = text.count(old_string) if old_string else 0
    if count == 0:
        raise ValueError("old_string is not in the file.")
    if count > 1 and not replace_all:
        raise ValueError(f"old_string occurs {count} times. Add more context or use replace_all.")
    file.write_text(text.replace(old_string, new_string), encoding="utf-8")
    return f"Replaced {count} occurrence(s) in {file}."


if __name__ == "__main__":
    # Stateless: Turnstone does not lose a session when this pod restarts
    mcp.run("streamable-http", host="0.0.0.0", port=8000, stateless_http=True)
