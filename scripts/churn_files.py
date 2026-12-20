#!/usr/bin/python3
"""Writes files the way a build does: 200 new files per second in 20 folders, in build/churn.

    scripts/churn_files.py <seconds>
"""
import os
import sys
import time

root = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "build", "churn")
folders = [os.path.join(root, f"d{i}") for i in range(20)]
for d in folders:
    os.makedirs(d, exist_ok=True)
end = time.time() + float(sys.argv[1])
while time.time() < end:
    start = time.time()
    for d in folders:
        for n in range(10):
            with open(os.path.join(d, "t.tmp"), "w") as f:
                f.write("x")
            os.replace(os.path.join(d, "t.tmp"), os.path.join(d, f"f{n}"))
    time.sleep(max(0, 1 - (time.time() - start)))
