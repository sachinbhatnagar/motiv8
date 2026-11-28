#!/usr/bin/env python3
"""Tiny interactive shell for the Shure MV7's HID text protocol.

Setup:  pip3 install hidapi
Run:    python3 mv7-shell.py            (interactive, type `help`)
        python3 mv7-shell.py fwVersion  (one command, then exit)

Quit ShurePlus MOTIV / Motiv8 first so only one program talks to the mic.
"""
import sys
import hid

VENDOR, PRODUCT, CONTROL_PAGE = 0x14ED, 0x1012, 0xFF00


def open_mic():
    for d in hid.enumerate(VENDOR, PRODUCT):
        if d["usage_page"] == CONTROL_PAGE:  # skip the media-keys interface
            dev = hid.device()
            dev.open_path(d["path"])
            return dev
    sys.exit("No MV7 found. Is it plugged in by USB?")


def send(dev, command):
    # Report ID 0x00, then the ASCII command zero-padded to 64 bytes.
    dev.write([0x00] + list(command.encode().ljust(64, b"\0")))
    # One command can produce several 64-byte replies, so read until quiet.
    while True:
        report = dev.read(64, 300)
        if not report:
            break
        line = bytes(report).split(b"\0")[0].decode(errors="replace").strip()
        if line:
            print("  <-", line)


def main():
    dev = open_mic()
    try:
        if len(sys.argv) > 1:
            send(dev, " ".join(sys.argv[1:]))
            return
        print("Connected to MV7. Type a command (`help` lists them), Ctrl-D to quit.")
        while True:
            try:
                command = input("mv7> ").strip()
            except EOFError:
                break
            if command:
                send(dev, command)
    finally:
        dev.close()


if __name__ == "__main__":
    main()
