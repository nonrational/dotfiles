# Objects deep-merge, arrays concatenate with later exact duplicates dropped,
# anything else takes the later value.
def merge($a; $b):
  if ($a | type) == "object" and ($b | type) == "object" then
    reduce ($b | keys_unsorted[]) as $k ($a;
      .[$k] = (if has($k) then merge(.[$k]; $b[$k]) else $b[$k] end))
  elif ($a | type) == "array" and ($b | type) == "array" then
    reduce ($a + $b)[] as $e ([]; if any(.[]; . == $e) then . else . + [$e] end)
  else $b end;

# A tombstone records a removal the human made on the machine, so it survives
# recompilation; one gone stale (its path no longer holds a container) is a no-op. Key form deletes the key; entry form drops one array entry.
def apply_tombstones($items):
  reduce ($items[] | select(.op == "remove")) as $t (.;
    if $t | has("entry") then
      if ((try getpath($t.path) catch null) | type) == "array"
      then setpath($t.path; getpath($t.path) | map(select(. != $t.entry)))
      else . end
    else (. as $in | try delpaths([$t.path]) catch $in) end);
