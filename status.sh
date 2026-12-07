#!/bin/bash
# Same as: ./mw status
exec "$(dirname "$0")/mw" status "$@"
