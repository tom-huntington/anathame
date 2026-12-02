# Day 2 part 1
&fras "2.in"
indexin "roygbv"    # colour -> position in cycle (6 = not found, e.g. newline)
keep by less 6      # drop the trailing newline
join 0              # robot starts on red (0)
stencil subtract    # step between consecutive targets
subtract 1
modulo 6
add 1               # distance 1..6 (0 becomes 6)
reduce add

# Day 2 part 2: every move goes one lap forward, ending on the lowest colour
&fras "2.in"
indexin "oygbvr"    # o=0 .. r=5
keep by less 6      # drop the trailing newline
add fork(reduce min)(multiply 6 length)
subtract 5          # 6*len + min index - 5
