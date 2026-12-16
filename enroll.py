#!/usr/bin/python3
import os
from pathlib import Path

command = Path(__file__).resolve().with_name("guard")
os.execv(command, [str(command), "enroll"])
