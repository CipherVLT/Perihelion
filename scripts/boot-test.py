#!/usr/bin/env python3
"""Helpers for scripts/boot-test.sh: talk to QEMU over QMP (screenshots) and
read what is on the screen with Tesseract.

  boot-test.py shot  QMP_SOCKET OUT.png
  boot-test.py ocr   IMAGE.png            # prints the text on the screen
"""
import json
import socket
import subprocess
import sys


def qmp_screendump(sock_path, out):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(30)
    s.connect(sock_path)
    f = s.makefile("rw")
    f.readline()  # greeting

    def call(cmd, **args):
        f.write(json.dumps({"execute": cmd, "arguments": args}) + "\n")
        f.flush()
        while True:
            reply = json.loads(f.readline())
            if "return" in reply or "error" in reply:
                return reply

    call("qmp_capabilities")
    reply = call("screendump", filename=out, format="png")
    if "error" in reply:
        sys.exit("screendump failed: %s" % reply["error"])


def ocr(image):
    big = image + ".big.png"
    subprocess.run(["convert", image, "-resize", "200%", "-colorspace", "Gray", big], check=True)
    out = subprocess.run(["tesseract", big, "stdout", "--psm", "6"], capture_output=True, text=True)
    sys.stdout.write(out.stdout)


if __name__ == "__main__":
    if sys.argv[1:2] == ["shot"] and len(sys.argv) == 4:
        qmp_screendump(sys.argv[2], sys.argv[3])
    elif sys.argv[1:2] == ["ocr"] and len(sys.argv) == 3:
        ocr(sys.argv[2])
    else:
        sys.exit(__doc__)
