#!/bin/bash
# Same as: ./mw report
exec "$(dirname "$0")/mw" report "$@"
