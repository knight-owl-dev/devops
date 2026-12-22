#!/usr/bin/env bash
# JSON helpers.

# Render a JSON string array from the given arguments.
#
# Examples:
#   json_array            -> []
#   json_array a          -> ["a"]
#   json_array a b        -> ["a","b"]
#
# Arguments:
#   $@ - Array elements (assumed free of characters needing JSON escaping,
#        e.g. image names)
#
# Outputs:
#   The JSON array on stdout
json_array() {
  local json="[]"
  if [[ $# -gt 0 ]]; then
    local joined
    joined="$(printf '"%s",' "$@")"
    json="[${joined%,}]"
  fi
  echo "${json}"
}

# Render a JSON object of string values from key/value argument pairs.
#
# Examples:
#   json_object                  -> {}
#   json_object ci-tools 1.8.6   -> {"ci-tools":"1.8.6"}
#
# Arguments:
#   $@ - Alternating keys and values (assumed free of characters needing JSON
#        escaping, e.g. image names and versions)
#
# Outputs:
#   The JSON object on stdout
json_object() {
  if (($# % 2)); then
    echo "ERROR: json_object needs key/value pairs" >&2
    return 1
  fi
  local json="{}"
  if [[ $# -gt 0 ]]; then
    local joined
    joined="$(printf '"%s":"%s",' "$@")"
    json="{${joined%,}}"
  fi
  echo "${json}"
}
