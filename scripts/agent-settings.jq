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

# Machine drift between the last-applied baseline $a and the live file $l, as
# items (see the schema in the design). Arrays compare by membership, so a tool
# that reorders keys or entries reports nothing. $owned keys are skipped
# because the machine owns their values outright.
def _drift($a; $l; $p):
  if ($a | type) == "object" and ($l | type) == "object" then
    ([$a, $l | keys_unsorted[]] | unique[]) as $k
    | if ($a | has($k)) and ($l | has($k) | not) then
        {op: "remove", path: ($p + [$k]), value: $a[$k]}
      elif ($a | has($k) | not) and ($l | has($k)) then
        {op: "add", path: ($p + [$k]), value: $l[$k]}
      else _drift($a[$k]; $l[$k]; $p + [$k]) end
  elif ($a | type) == "array" and ($l | type) == "array" then
    (($l[] | select(. as $e | $a | any(. == $e) | not)) as $e
      | {op: "add", path: $p, entry: $e}),
    (($a[] | select(. as $e | $l | any(. == $e) | not)) as $e
      | {op: "remove", path: $p, entry: $e})
  elif $a == $l then empty
  else {op: "change", path: $p, from: $a, to: $l} end;

def drift($a; $l; $owned):
  _drift($a | with_entries(select(.key as $k | $owned | index($k) | not));
          $l | with_entries(select(.key as $k | $owned | index($k) | not));
          []);

# Lay the machine drift $m over the compiled settings $c. Where the repo has
# since changed the same spot, the repo value stands and the item is reported
# as a conflict.
def apply_machine($c; $m):
  reduce $m[] as $i ({result: $c, conflicts: []};
    .result as $r
    # The repo may have turned an object on this path into a scalar; the
    # lookup then throws, and the repo value stands as a conflict.
    | (try ($r | {v: getpath($i.path)}) catch null) as $w
    | if $w == null then .conflicts += [$i]
      else $w.v as $cur
      | if $i.op == "add" and ($i | has("entry")) then
        if ($cur | type) == "array" then
          .result |= setpath($i.path; if $cur | any(. == $i.entry) then $cur else $cur + [$i.entry] end)
        elif $cur == null then .result |= setpath($i.path; [$i.entry])
        else .conflicts += [$i] end
      elif $i.op == "add" then
        if $cur == null or $cur == $i.value then .result |= setpath($i.path; $i.value)
        else .conflicts += [$i] end
      elif $i.op == "change" then
        # $cur == $i.to: a keep or adopt already folded the change into the repo side.
        if $cur == $i.from or $cur == $i.to then .result |= setpath($i.path; $i.to)
        else .conflicts += [$i] end
      elif $i | has("entry") then
        if ($cur | type) == "array" then
          .result |= setpath($i.path; $cur | map(select(. != $i.entry)))
        else . end
      else
        if $cur == $i.value then .result |= delpaths([$i.path])
        elif $cur == null then .
        else .conflicts += [$i] end
      end
      end);
