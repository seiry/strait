#!/usr/bin/env python3
"""Prints which accelerator macOS runs for each pointer service.

IOHIDTableAcceleration on a mouse means Strait's Windows curve is in place.
"""
import plistlib
import re
import subprocess


def run(*args):
    return subprocess.run(args, capture_output=True, check=True).stdout


def products():
    names = {}
    services = run("hidutil", "list").decode().split("Devices:")[0]
    for line in services.splitlines():
        columns = line.split()
        if len(columns) > 10 and re.fullmatch(r"0x[0-9a-f]+", columns[5]):
            names[int(columns[5], 16)] = " ".join(columns[8:-2])
    return names


def scroll_filter(node):
    if isinstance(node, dict):
        if node.get("Class") == "IOHIDPointerScrollFilter":
            return node
        node = list(node.values())
    if isinstance(node, list):
        for child in node:
            found = scroll_filter(child)
            if found:
                return found
    return None


names = products()
for record in plistlib.loads(run("hidutil", "dump", "services"))["ServiceRecords"]:
    accelerator = (scroll_filter(record) or {}).get("Pointer Accelerator")
    if not accelerator:
        continue
    service = record["IORegistryEntryID"]
    kind = accelerator.get("Accelerator", {}).get("Class", accelerator.get("Class"))
    print(f"{hex(service):<14} {names.get(service, '(unnamed)'):<46} {kind}")
