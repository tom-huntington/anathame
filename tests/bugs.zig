const std = @import("std");
const expected_result = @import("helpers.zig").expected_result;

test "delta passes an allocated f(x) to a dyadic scope" {
    // fetchline,𝕫 returns "is +17,-161 from A" (18 characters), but the scope
    // {kestrel length} sees an empty array and returns 0.
    try expected_result(
        \\"\nA is at 10606,13707\nB is +17,-161 from A\n"
    ,
        \\fetchline = δ{ format,"\n_ (.*)"  Flip regex.first }
        \\t =\\λ fetchline,𝕫 |δ {kestrel length}
        \\λ "B" 5 |> t,𝕩
    , "18", @src());
}
