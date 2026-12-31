"""Run the real terminal prompts with isolated state, fake installers and no system changes."""
import errno
import os
import pty
import select
import signal
import tempfile
import time
from pathlib import Path


FAKES = r"""
source ./dist/linux-init.sh
precheck() { :; }
detect_os() { PRETTY_NAME=Test; OS_FAMILY=debian; }
run_cmd() { exit 81; }
for n in {1..12}; do eval "step_$n() { exit 82; }"; done
step_3() { echo 3 >> "$BASE/actions"; }
step_8() { echo 8 >> "$BASE/actions"; }
step_10() { echo 10 >> "$BASE/actions"; }
docker_preflight() { return 0; }
panel_present() { return 1; }
panel_space() { return 0; }
panel_arch() { return 0; }
panel_free_port() { valid_port "$1" && [[ "$1" != 22222 ]]; }
panel_firewall() { return 1; }
panel_require_tools() { return 0; }
panel_extract() { return 0; }
panel_prepare_installer() { return 0; }
panel_install() { echo 14 >> "$BASE/actions"; }
panel_healthy() { return 0; }
panel_random() { if [[ "$1" == 10 ]]; then echo mock_private_path; else echo mock_fake_random; fi; }
main
"""


def exercise(keys, expected, fragments):
    with tempfile.TemporaryDirectory() as base:
        pid, stream = pty.fork()
        if pid == 0:
            env = dict(PATH=os.environ["PATH"], TERM="xterm", NO_COLOR="1", BASE=base,
                       LINUX_INIT_LOG_DIR=base + "/log", LINUX_INIT_STATE_DIR=base + "/state",
                       LINUX_INIT_LOCK=base + "/lock", LINUX_INIT_BACKUP_ROOT=base + "/backup")
            os.execvpe("bash", ["bash", "-c", FAKES], env)
        raw = bytearray()
        try:
            os.write(stream, keys.encode())
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                if not select.select([stream], [], [], 0.25)[0]:
                    continue
                try:
                    data = os.read(stream, 8192)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        break
                    raise
                if not data:
                    break
                raw.extend(data)
            else:
                os.kill(pid, signal.SIGKILL)
                raise TimeoutError("终端未能退出")
        finally:
            os.close(stream)
            _, status = os.waitpid(pid, 0)
        text = raw.decode(errors="replace")
        assert status == 0, text[-900:]
        actions = Path(base, "actions")
        assert (actions.read_text().split() if actions.exists() else []) == expected, text[-900:]
        for fragment in fragments:
            assert fragment in text, (fragment, text[-900:])
        if "14" in expected:
            assert text.count("mock_fake_random") == 1 and "mock_private_path" in text
        for file in Path(base).rglob("*"):
            if file.is_file():
                assert b"mock_" not in file.read_bytes(), file


if __name__ == "__main__":
    os.chdir(Path(__file__).resolve().parent.parent)
    exercise("\n\n\n", [], ["核对安装计划", "已取消"])
    exercise("p\ne\n99\n10123\n!\nadmin_2\ny\n", ["10", "14"],
             ["未占用", "账号限", "10123", "admin_2", "SSH 隧道"])
    exercise("\n8\n2\nb\n\n3\ny\n", ["3", "8"], ["请输入 1 到 5", "常用工具"])
    exercise("m\n3 bad\nc\nq\n", [], ["无效编号", "可用磁盘"])
    exercise("m\n3 8\n\n", [], ["核对安装计划", "已取消"])
    exercise("p\nb\n3 8\ny\n", ["3", "8"], ["安装常用软件"])
    exercise("m\n14\ny\n", ["14"], ["初始密码"])
    print("PASS 中文交互、默认取消、返回重选、纠错、模块选择和密码仅显示于终端")
