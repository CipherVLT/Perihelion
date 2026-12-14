#!/usr/bin/env python3
"""Turn Fedora's stock installer grub.cfg into the Perihelion boot menu.

The menu this writes has two entries and nothing else:

  Install Perihelion                      (the default)
  Install Perihelion (basic graphics ...) (the same, with nomodeset)

Both pass inst.ks=<the install media>:/perihelion.ks. Fedora's own entries
("Install Fedora", "Test this media", the Troubleshooting submenu with its
rescue mode) are dropped, so nothing the Perihelion ISO can boot gives a plain
Fedora installer.

Usage:
  patch-grub.py patch STOCK.cfg OUT.cfg [--extra "ARGS"]
  patch-grub.py check FILE.cfg           # exit 1 unless FILE is a Perihelion menu
  patch-grub.py selftest
"""
import re
import sys

KS_PATH = "/perihelion.ks"
TITLE = "Install Perihelion"
TITLE_SAFE = "Install Perihelion (basic graphics: use this if the screen stays black)"
CLASSES = "--class fedora --class gnu-linux --class gnu --class os"
TIMEOUT = 10


def scan_blocks(text):
    """Split into (header_lines, top-level blocks). A block is a menuentry or
    submenu from its first line to the line that closes its braces."""
    header, blocks, current, depth = [], [], None, 0
    for line in text.splitlines():
        if current is None:
            if depth == 0 and re.match(r"\s*(menuentry|submenu)\b", line):
                current = [line]
            elif blocks:
                continue  # stuff between/after blocks (comments, if/fi) is dropped
            else:
                header.append(line)
                continue
        else:
            current.append(line)
        quote = None
        for ch in line:
            if quote:
                if ch == quote:
                    quote = None
            elif ch in "'\"":
                quote = ch
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
        if current is not None and depth == 0:
            blocks.append(current)
            current = None
    if current is not None or depth != 0:
        raise SystemExit("patch-grub: unbalanced braces in grub.cfg")
    return header, blocks


def block_title(block):
    m = re.match(r"\s*(?:menuentry|submenu)\s+(?:'([^']*)'|\"([^\"]*)\"|(\S+))", block[0])
    return next(g for g in m.groups() if g is not None) if m else ""


def kernel_args(block):
    return " ".join(block)


def find_install_entry(blocks):
    """The stock plain 'Install Fedora' entry: has inst.stage2=, and is not a
    media check, rescue or basic-graphics variant."""
    for block in blocks:
        if re.match(r"\s*submenu\b", block[0]):
            continue
        body = kernel_args(block)
        if "inst.stage2=" in body and not re.search(r"rd\.live\.check|inst\.rescue|nomodeset", body):
            return block
    return None


def patch_entry(block, title, extra, add_nomodeset=False):
    out = []
    saw_linux = False
    for i, line in enumerate(block):
        if i == 0:
            out.append("menuentry '%s' %s {" % (title, CLASSES))
            continue
        m = re.match(r"(\s*)(linux(?:efi)?)(\s+\S+)(\s+.*)?$", line)
        if m:
            args = (m.group(4) or "").rstrip()
            s = re.search(r"inst\.stage2=(\S+)", args)
            if not s:
                raise SystemExit("patch-grub: install entry has no inst.stage2=: %r" % line)
            args = re.sub(r"\s*inst\.ks=\S+", "", args)
            args += " inst.ks=%s:%s" % (s.group(1), KS_PATH)
            if add_nomodeset:
                args += " nomodeset"
            if extra:
                args += " " + extra
            out.append("%s%s%s%s" % (m.group(1), m.group(2), m.group(3), args))
            saw_linux = True
        else:
            out.append(line)
    if not saw_linux:
        raise SystemExit("patch-grub: install entry has no linux/linuxefi line")
    return out


def patch(text, extra=""):
    header, blocks = scan_blocks(text)
    depth_ifs = sum(1 for l in header if re.match(r"\s*if\b", l)) - sum(1 for l in header if re.match(r"\s*fi\b", l))
    if depth_ifs:
        raise SystemExit("patch-grub: unbalanced if/fi before the first menu entry")
    entry = find_install_entry(blocks)
    if entry is None:
        titles = [block_title(b) for b in blocks]
        raise SystemExit("patch-grub: no stock install entry found; entries: %r" % titles)
    out, saw_default, saw_timeout = [], False, False
    for line in header:
        if re.match(r"\s*set\s+default=", line):
            out.append('set default="0"')
            saw_default = True
        elif re.match(r"\s*set\s+timeout=", line):
            out.append("set timeout=%d" % TIMEOUT)
            saw_timeout = True
        else:
            out.append(line)
    if not saw_default:
        out.insert(0, 'set default="0"')
    if not saw_timeout:
        out.append("set timeout=%d" % TIMEOUT)
    out.append("")
    out.append("### Perihelion installer menu (scripts/patch-grub.py): Perihelion only")
    out += patch_entry(entry, TITLE, extra)
    out += patch_entry(entry, TITLE_SAFE, extra, add_nomodeset=True)
    out.append("")
    result = "\n".join(out)
    problems = check(result)
    if problems:
        raise SystemExit("patch-grub: the result failed its own check:\n  " + "\n  ".join(problems))
    return result


def check(text):
    """Problems that would let a Perihelion ISO boot something that isn't the
    Perihelion installer. Empty list = fine."""
    problems = []
    try:
        header, blocks = scan_blocks(text)
    except SystemExit as e:
        return [str(e)]
    if not blocks:
        return ["no menu entries"]
    if any(re.match(r"\s*submenu\b", b[0]) for b in blocks):
        problems.append("has a submenu (Troubleshooting / rescue)")
    entries = [b for b in blocks if re.match(r"\s*menuentry\b", b[0])]
    if len(entries) != 2:
        problems.append("expected exactly 2 menu entries, found %d: %r" % (len(entries), [block_title(b) for b in entries]))
    for b in entries:
        title, body = block_title(b), kernel_args(b)
        if not title.startswith(TITLE):
            problems.append("entry %r is not a Perihelion entry" % title)
        if "Fedora" in title:
            problems.append("entry %r names Fedora" % title)
        if not re.search(r"inst\.ks=\S+:%s(\s|$)" % re.escape(KS_PATH), body):
            problems.append("entry %r does not pass inst.ks=...:%s" % (title, KS_PATH))
        if "rd.live.check" in body:
            problems.append("entry %r runs the media check first" % title)
        if "inst.rescue" in body:
            problems.append("entry %r is a rescue entry" % title)
    if not entries or not re.match(r"\s*menuentry\s+'%s'" % re.escape(TITLE), entries[0][0]):
        problems.append("the first entry is not 'Install Perihelion'")
    default = [l for l in header if re.match(r"\s*set\s+default=", l)]
    if not default or not re.search(r'default="?0"?\s*$', default[-1]):
        problems.append("default entry is not the first one")
    return problems


STOCK_UEFI = """set default="1"

function load_video {
  insmod all_video
}

load_video
set gfxpayload=keep
insmod gzio
insmod part_gpt
insmod ext2

set timeout=60
### END /etc/grub.d/00_header ###

search --no-floppy --set=root -l 'Fedora-S-dvd-x86_64-45'

### BEGIN /etc/grub.d/10_linux ###
menuentry 'Install Fedora 45'  --class fedora --class gnu-linux --class gnu --class os {
\tlinuxefi /images/pxeboot/vmlinuz inst.stage2=hd:LABEL=Fedora-S-dvd-x86_64-45 quiet
\tinitrdefi /images/pxeboot/initrd.img
}
menuentry 'Test this media & install Fedora 45' --class fedora --class gnu-linux --class gnu --class os {
\tlinuxefi /images/pxeboot/vmlinuz inst.stage2=hd:LABEL=Fedora-S-dvd-x86_64-45 rd.live.check quiet
\tinitrdefi /images/pxeboot/initrd.img
}
submenu 'Troubleshooting -->' {
\tmenuentry 'Install Fedora 45 in basic graphics mode'  --class fedora --class gnu-linux --class gnu --class os {
\t\tlinuxefi /images/pxeboot/vmlinuz inst.stage2=hd:LABEL=Fedora-S-dvd-x86_64-45 nomodeset quiet
\t\tinitrdefi /images/pxeboot/initrd.img
\t}
\tmenuentry 'Rescue a Fedora system' --class fedora --class gnu-linux --class gnu --class os {
\t\tlinuxefi /images/pxeboot/vmlinuz inst.stage2=hd:LABEL=Fedora-S-dvd-x86_64-45 inst.rescue quiet
\t\tinitrdefi /images/pxeboot/initrd.img
\t}
}
"""


def selftest():
    uefi = patch(STOCK_UEFI, extra="console=ttyS0,115200")
    assert not check(uefi), check(uefi)
    assert uefi.count("menuentry") == 2, uefi
    assert "Fedora 45" not in uefi.split("### Perihelion")[1], uefi
    assert 'set default="0"' in uefi and "set timeout=10" in uefi
    assert "inst.ks=hd:LABEL=Fedora-S-dvd-x86_64-45:/perihelion.ks quiet" not in uefi
    assert "console=ttyS0,115200" in uefi
    assert uefi.count("nomodeset") == 1
    bios = patch(STOCK_UEFI.replace("linuxefi", "linux").replace("initrdefi", "initrd"))
    assert not check(bios) and "linuxefi" not in bios
    assert check(STOCK_UEFI), "the stock menu must fail the check"
    # the check must reject each way a Perihelion menu could go wrong
    assert check(uefi.replace(" inst.ks=hd:LABEL=Fedora-S-dvd-x86_64-45:/perihelion.ks", "", 1))
    assert check(uefi + "submenu 'x' {\n}\n")
    assert check(uefi.replace("Install Perihelion'", "Install Fedora'", 1))
    assert check(uefi.replace('set default="0"', 'set default="1"'))
    try:
        patch("set default=0\nmenuentry 'x' {\n\tlinux /a b\n}\n")
    except SystemExit:
        pass
    else:
        raise AssertionError("a menu with no stock install entry must be refused")
    print("patch-grub selftest: ok")


def main(argv):
    if argv[:1] == ["selftest"]:
        selftest()
    elif argv[:1] == ["check"] and len(argv) == 2:
        problems = check(open(argv[1]).read())
        for p in problems:
            print("%s: %s" % (argv[1], p), file=sys.stderr)
        sys.exit(1 if problems else 0)
    elif argv[:1] == ["patch"] and len(argv) in (3, 5):
        extra = argv[4] if len(argv) == 5 and argv[3] == "--extra" else ""
        text = open(argv[1]).read()
        open(argv[2], "w").write(patch(text, extra))
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main(sys.argv[1:])
