#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 -B Scripts/pacing/test_frame_metrics.py
