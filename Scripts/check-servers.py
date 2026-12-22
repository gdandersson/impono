"""Run with asyncssh, pyftpdlib, Swift and .NET installed. Loopback and disposable data only."""
import asyncio
import logging
import os
from pathlib import Path
import tempfile
import threading

import asyncssh
from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler
from pyftpdlib.servers import FTPServer


class SSH(asyncssh.SSHServer):
    def begin_auth(self, username):
        return True

    def password_auth_supported(self):
        return True

    def validate_password(self, username, password):
        return (username, password) == ("fixture", "local test")


async def check(root):
    logging.basicConfig(level=logging.ERROR)
    for service in ["FTP", "SFTP"]:
        (root / service / "Test folder").mkdir(parents=True)
        (root / service / "Other").mkdir()
    auth = DummyAuthorizer()
    auth.add_user("fixture", "local test", str(root / "FTP"), perm="elradfmw")
    FTPHandler.authorizer = auth
    ftp = FTPServer(("127.0.0.1", 0), FTPHandler)
    done = threading.Event()

    def serve():
        while not done.is_set():
            ftp.serve_forever(timeout=0.1, blocking=False, handle_exit=False)
        ftp.close_all()

    thread = threading.Thread(target=serve, daemon=True)
    thread.start()
    key = asyncssh.generate_private_key("ssh-ed25519")
    ssh = await asyncssh.create_server(SSH, "127.0.0.1", 0, server_host_keys=[key],
        sftp_factory=lambda chan: asyncssh.SFTPServer(chan, chroot=str(root / "SFTP")))
    env = dict(os.environ, FTP_PORT=str(ftp.socket.getsockname()[1]), SFTP_PORT=str(ssh.get_port()),
               SFTP_PIN=key.get_fingerprint())

    async def run(phase, *args):
        env["IMPONO_SERVER_TEST"] = phase
        process = await asyncio.create_subprocess_exec(*args, env=env)
        if await process.wait():
            raise RuntimeError(f"{phase} failed")

    try:
        swift = ["swift", "test", "--filter", "ServerTests"]
        await run("create", *swift)
        await run("exchange", "dotnet", "run", "--project", "Windows/Checks", "--", str(root))
        await run("read", *swift)
        for service in ["FTP", "SFTP"]:
            assert not (root / service / "Not present").exists()
            folder = root / service / "Test folder" / "Impono History"
            assert len(list(folder.glob("*.clip"))) == 1
            assert len(list(folder.glob("*.removed"))) == 2
            assert not list(folder.glob("*.tmp"))
            assert all(b"Windows" not in p.read_bytes() for p in folder.iterdir())
        print("FTP and SFTP round trips passed.")
    finally:
        done.set()
        thread.join()
        ssh.close()
        await ssh.wait_closed()


if __name__ == "__main__":
    os.chdir(Path(__file__).resolve().parents[1])
    with tempfile.TemporaryDirectory() as work:
        asyncio.run(check(Path(work)))
