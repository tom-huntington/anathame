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
