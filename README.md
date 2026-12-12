# Anathame

A glyphless tacit array programming language. Examples in tests/aoc.zig.

Tacit programming using Lisp like syntax but with implicit opening and closing brackets.
`|` is an closing bracket with implicit opening bracket at current scope start.
Which combinator is specified infix `|comb`
```
a |comb1 b c |comb2 d = comb2(comb1(a b c) d)
```

The diagrams at https://www.uiua.org/docs/combinators are most helpful. `|b` and `|b₁` are implicit. Combinators are written with ASCII names, e.g. `|sig`, `|phi1`, `|chi`, or their Unicode spellings `|σ`, `|φ₁`, `|χ`. The single-letter combinators are spelt with Mathematical Script letters: `|𝒷` `|𝓈` `|𝒹` `|𝒹₂` `|𝓃` `|𝓍` `𝓌` `𝒸`.
`anathame fmt <file>...` rewrites ASCII names to Unicode (also `lambda` `Lambda` `_x` `_y` `_f` `_g` `_f1` `_f2` to `λ` `Λ` `𝕩` `𝕪` `𝕗` `𝕘` `𝕗₁` `𝕗₂`, and `inf` to `∞`); `run` does this before running, and `watch` on each change. It also lists the standard library definitions a file uses, such as `differences = Stencil,2 Flip sub`, in an `# std imports` comment at the end of the file.
In a dyadic scope the implicit composition is `|b₁`, so the first function must be dyadic: a monadic one would discard the second argument, and is an error. To transform one argument first use `|delta` (x), `|d` (y) or `|psi` (both).
The 3-function combinators check the first function's arity: `|d2`/`|x` take a monadic one, `|chi`/`|phi1` a dyadic one.

| Arity pattern | Combinator  | Definition |
| :--- | :---: | :--- |
| 11.1 | b, 𝒷 | b(f,g) = x -> g(f(x))    |
| 21.2   | b₁ | b₁(f,g) = x y -> g(f(x, y)) |
| 12.1 | s, 𝓈 | s(f,g) = x -> g(x, f(x)) |
| 12.1 | sig, σ | σ(f,g) = x -> g(f(x), x) |
| 12.2 | d, 𝒹 | d(f,g) = x y -> g(x, f(y)) |
| 12.2 | delta, δ | δ(f,g) = x y -> g(f(x), y) |
| 12.2 | psi, ψ |  ψ(f,g) = x y -> g(f(x), f(y)) |
| 112.1 | phi, φ | φ(f,g,h) = x -> h(f(x),g(x)) |
| 112.2 | d2, 𝒹₂ |  d₂(f,g,h) = x y -> h(f(x),g(y)) |
| 22.2 | n, 𝓃 | n(f,g) = x y -> g(x,f(x,y)) |
| 22.2 | nu, ν | ν(f,g) = x y -> g(f(x,y),y) |
| 122.2 | x, 𝓍 | x(f,g,h) = x y -> h(f(x),g(x,y))  | 
| 212.2 | chi, χ | χ(f,g,h) = x y -> h(f(x,y),g(y)) |
| 222.2 | phi1, φ₁ |  φ₁(f,g,h) = x y -> h(f(x,y),g(x,y)) |
| 2.1 | w, 𝓌 | w(f) = x -> f(x, x) |
| 2.2 | c, 𝒸 | c(f) = x y -> f(y, x) |

Combinators can also be written prefix: `comb(a b c)` is `(a |comb b c)` and `comb{a b c}` is `{a |comb b c}`.
The monadic combinators `w` and `c` take one dyadic function and are only written prefix,
before a dyadic scope: `w\\ ...`, `w{...}`, `w lambda\ ...` or `w\lambda ...` (likewise `c`).
`w`, `c`, `𝓌` and `𝒸` are always these combinators, so they cannot be used as names.
`lambda` (`λ`) is a token of its own after `w`, `c`, `𝓌`, `𝒸` or another `lambda`, so `wlambda\` is
`w lambda\` and `lambdalambda` is `lambda lambda`, but `count` is one name.


`\` is an opening bracket with implicit closing bracket at current scope end.
```
a |comb1 \ b |comb2 c = comb1(a comb2(b c))
```

The arity of a scope must be declared. `()` is a monadic scope, `{}` is dyadic.
`\` is monadic, `\\` is dyadic. Each combinator `|comb` has unqiue arity.
A definition whose body is a single function of known arity needs no scope: `differences = Stencil,2 Flip sub`, `dec = sub,1`.
A combination of functions does: `total =\ deshape sum`.

Higher order functions have Haskell's call syntax.
Monadic high order functions are capitialized and consume one argument to right: `Reduce add`.
Dyadic high order functions are title case and consume two arguments to right `InnerProduct mul add`.

User defined HOFs start with `Lambda` (formatted `Λ`); `_f` (`𝕗`) is the first
function argument and `_g` (`𝕘`) the second. A digit gives the arity the function must have: `_f1` (`𝕗₁`) takes a
monadic function and `_f2` (`𝕗₂`) a dyadic one, checked where the HOF is used; a bare `_f` takes either, as `Repeat` does. As with other definitions, a body that is a single
function needs no scope, and one combining functions does: `Lambda\ ...`. Their names are title case:
one word when monadic, two words when dyadic. Like built-in HOFs, `Hof,3 f` is `{Hof f},3`: the comma
binds the second argument of the dyadic function the HOF makes, which a placeholder lambda names `_y`.
```
Twice =Lambda\ _f1 _f1
BothThen =Lambda\ _f1 |phi _g1 couple
Scale = Lambda \lambda _f1 mul,_y
\ Twice add,1 Scale,3 sq
```
The standard library HOFs `Filter` (`Lambda\ _f1 |s keep.comp`), `Pairwise` (`Lambda Stencil,2 _f`),
`Sort.by` (`Lambda\ _f1 rise |s select`) and `Fix` (`Lambda Repeat.comp,inf _f`) are defined the same way; `Fix` and `Pairwise` take a function of either arity.
`Repeat,inf f` repeats `f` until its value stops changing.
With a dyadic `f`, `Repeat,n f` is dyadic and holds `y` constant: `x y -> f(...f(f(x, y), y)..., y)`, so `Repeat,3 add` on `1` and `10` is `31`. `Join Repeat,n f` holds `x` constant instead, as `Fix` of a dyad needs in a monadic chain: `Join Fix mul.mat.boolean`.
`Replaceif f` (`Lambda \lambda Each.comp _f1 |s Switchuiua identity kite,_y`) is dyadic: it replaces each component of `x`
for which `f` is truthy with `y`: `Replaceif,0 (mod,2)` on `[1 2 3 4]` is `[0 2 0 4]`; `Replaceif.vec` replaces vectors.
`Select f` (`Lambda Switch.comp [{_f2 kestrel kite}]`) is dyadic: it returns `x` when `f` on `x` and `y` is `0`, and `y` when it is `1`:
`Select greater` is `min` for scalars, and `Reduce Select less` on `[3 9 2]` is `9`. `f` must return a scalar.
`Select.comp f` selects per component: it calls `f` on each pair of components of `x` and `y`, whose frames broadcast, and takes the component of `x` or `y`:
`Select.r less` on `[1 7 3]` and `[4 5 6]` is `[4 7 6]`, and `Select.vec {sum |psi less}` on `[1_2 3_4]` and `[0_0]` is `[1_2 3_4]`.

`[{ ... }]` holds the arguments of a HOF that takes three or more: `Fanout`, `Recurse`, `Match`, `Switch` and `Where`.
Each item is one function or value, so a combination of functions needs its own scope: `[{sum (sort first) Reduce mul}]`.
`fmt` writes `[{...}]` as `⟦...⟧` (Mathematical White Square Brackets), which parses the same.

`Fanout [{f g h}]` fans out to monadic functions: it calls each on its argument and returns the list of results,
`x -> [f(x) g(x) h(x)]`. Like `Each`, it stacks the results when they have the same shape and returns a tuple otherwise:
`mean =\ Fanout [{sum length}] Reduce div`.

`Match [{"f1" g1 "f2" g2 ...}]` takes pairs of a format string and a monadic function. It `antiformat`s its argument
with the first format string that matches and applies that string's function to the captures:
`Match [{"is _,_ from _" take,-1 "is between _ and _" sum}]` on `"is between 2 and 9"` is `11`. It fails when no format string matches.

`Switch [{makeindex f0 f1 f2 ...}]` takes functions of one arity, monadic or dyadic, and has that arity. It calls `makeindex`,
which must return a scalar index, then calls the function at that index with the same arguments:
`Switch [{less add sub}]` on `5` and `3` is `8`. `Switch.comp` switches per component: a dyadic switch on each pair of components of `x` and `y`, a monadic one on each component of `x`. `Switchuiua yes no` is the uiua-style switch, selecting by a boolean `y`, per row.
`Where [{makeindex f0 f1 ...}]` is the element-wise switch: it calls `makeindex` and every branch with the same arguments,
and each result must have the shape of `makeindex`'s. Each element is taken from the branch its index names:
`Where [{less add sub}]` on `[1 5 3]` and `[3 3 3]` is `[¯2 8 6]`.
`Where.vec`, `Where.mat`, `Where.block` and `Where.cell` switch whole components: the branches return a frame of
components, `makeindex` returns an array of the frame's shape, and each component is taken from the branch its index names.

`Piecewise [{f0 f1 ... fn}]` is dyadic: its second argument is a vector of `n` ascending thresholds, which split the reals into the `n+1` intervals
`(-∞, t0)`, `[t0, t1)`, …, `[t(n-1), ∞)`. It calls the monadic function of the interval its scalar first argument lies in on that argument:
`Piecewise,[0 10] [{negate (mul,2) (add,100)}]` on `-5`, `3` and `10` is `5`, `6` and `110`. There must be one more function than thresholds.

`Each` takes a monadic function. For a dyadic `f`, `Eachl f` (`Lambda Table.comp.whole _f2`) maps over the elements of `x`, passing the whole `y` to every call, and `Eachr f` (`Lambda Table.whole.comp _f2`) maps over `y` with `x` whole: `Eachl add` on `[1 2 3]` and `10` is `[11 12 13]`, and `Eachr.vec rotate` on a grid and `[1_0 0_1]` gives the grid rotated each way.
`Table f` applies a dyadic `f` to every pair of an element of `x` and an element of `y`; the result's shape is `x`'s frame, then `y`'s, then the shape of each call: `Table add` on `[1 2]` and `[10 20 30]` is `[11_21_31 12_22_32]`.
`Table.cx.cy` splits `x` into components `cx` and `y` into components `cy` (`.r`, `.vec`, `.mat`, `.block`, `.cell`, or `.whole`, the argument unsplit); a missing component is `.r`, which on a tuple takes its items whole. `Table.whole.vec rotate` on a grid and `[1_0 0_1]` gives the grid rotated each way, stacked along a new leading axis, and `Table.vec.vec equals.vec` compares every vector of `x` with every vector of `y`.

`Flatmap f` maps `f` over each element like `Each`, then concatenates the results along their leading axis,
so ragged results are joined too: `Flatmap iota` on `[1 2 3]` is `[0 0 1 0 1 2]`.
`Flatmap.tuple f` returns a tuple instead: tuple results are spliced in, and every item is given the same (lowest) rank,
so a matrix result among vector results is split into its rows.

No raw loops. `Reduce` is Haskell's foldl1, `Partials` is scanl1.

`Paths [{neighbors goal}]` is Uiua's `path`: it finds every shortest path from its argument, the start node, to a node for which `goal` returns non-zero.
`neighbors` returns the neighboring nodes as the rows of an array, or a tuple `(nodes, costs)`; without costs every step costs 1. Costs must not be negative, and a scalar cost applies to every neighbor.
Without costs the result is the paths stacked, shape `{paths, length, ...node}`: `[0 0] |> Paths [{(add,[0_1 1_0 0_-1 -1_0]) (equals,[1 2] Reduce and)}]` gives the 3 paths of length 4.
With costs it is the tuple `(path1, …, pathN, cost)`, as the paths may differ in length. When no goal is reachable it is just `(∞)`.
If any function is dyadic, `Paths` is dyadic and passes its second argument to it: `Paths,[1 2] [{(add,[0_1 1_0 0_-1 -1_0]) {equals Reduce and}}]`.
With a third function, `Paths [{neighbors goal heuristic}]` searches with A*, like Uiua's `path` with three functions. `heuristic` returns an estimate of the cost from a node to a goal; it must not overestimate, or a shortest path may be missed: `[0 0] |> Paths [{(add,[0_1 1_0 0_-1 -1_0]) (equals,[1 2] Reduce and) (sub,[1 2] abs Reduce add)}]`.
`Path [{...}]` takes the same two or three functions but stops at the first goal it reaches, like Uiua's `first path`: the result is one shortest path, shape `{length, ...node}`, or with costs the tuple `(path, cost)`.
When no goal is reachable it is an empty path, with costs `(path, ∞)`. As it need not find every tie, it can be much faster than `Paths`.
`Stencil,n f` applies `f` to each window of `n` rows (a dyadic `f` takes adjacent rows). The size may also be a vector `[h w]` of window sizes over the trailing axes (stride 1), with leading axes a frame as in `Overlap`,
or a matrix `[sizes strides]`: `Stencil,[3_3 2_2] id` on shape `{2,13,13}` is shape `{2,6,6,3,3}`; a one-row matrix `[[h w]]` uses the sizes as the strides (chunking).
`Overlap f` is a generic overlap-add, the inverse of `Stencil`. It is dyadic: its second argument is a vector of strides, one per window axis,
so `[s]` overlaps 1D windows and `[s t]` 2D windows (more stride axes than the windows have is `NotImplemented`).
The trailing axes `{n,w}` or `{n,m,h,w}` hold a window of shape `{w}` or `{h,w}` at each position `i` or `{i,j}`, placed at `i*s` or `{i*s,j*t}`;
the result has shape `{(n-1)*s+w}` or `{(n-1)*s+h,(m-1)*t+w}`. The elements that land on one cell are folded left to right with `f`,
in the order of the windows, cells no window covers are 0, and leading axes are a frame:
`Overlap,[1] mul` on `[2_3 5_7]` is `[2 15 7]`, `Overlap,[3] mul` is `[2 3 0 5 7]`, and `Overlap,[1 1] add` on shape `{2,2,2,2}` of ones is `[1_2_1 2_4_2 1_2_1]`.
Empty arrays for Monoids are supported. The binary monoids `and` `or` short circuit. 
`Scan`, `Accumulate` and `Transform` return a binary function that takes a seed.
`Accumulate,seed f` requires `f acc x` to return the shape of `acc`; `Transform,seed f` is the same fold but lets the accumulator change shape.
`Monadicfold,seeds f` is the list-monad fold, `(b -> a -> [b]) -> [b] -> [a] -> [b]`: it walks the items of a tuple or the rows of an array,
keeping a list of states that starts as `seeds`, whose rows are the states (so a single scalar state is `[0]`, not `0`). Each step calls `f state item` on every state and concatenates the results,
where a result of a state's shape is one state and a result one rank higher is a list of states (empty to drop a branch).
It returns the final states, shape `{n}` followed by the state shape: `[1 2] Monadicfold,[0] couple` is `[0 2 1 2]`, and `[1 2] Monadicfold,[0 5] couple` is `[0 2 1 2 5 2 1 2]`.
One cannot do without `Mapaccum`, signature `(a -> b -> (a,c)) -> a -> [b] -> [c]`.
Building `a -> b -> (a,c)` tacitly is sometimes difficult so we have `~>` "coroutines"
which can be inserted into a tacit expression computing `a -> b -> c` to yeild an intermediate result.
`Recurse [{base children combine}]` a triadic HOF for structured recursion https://www.uiua.org/docs/recur.
Results are memoized by key. Keys are arrays of the initial value's rank, but may differ in shape (e.g. strings of different lengths);
`base` returns null or an empty array when the node is not a base case. `children` returns one key, an array whose rows are keys, or a tuple of keys (which may differ in shape). Every result must have the same shape, fixed by the first one computed.

Partial application is comma `add,1` and binds to the trailing parameters.
Caret `sub^1` binds to the leading parameters: `\ sub^1` on `3` returns `-2`.

`->` is a lambda. The scope's arity and the number of parameters decide what the body is.
When every argument is a parameter, `\ a -> ...` or `\\ a, b -> ...`, the body is a value expression:
`x |> monadic function`, `x y |> dyadic function`, or C syntax such as `a*5`.
In C syntax `x^k` is `power(x,k)`, with the precedence of Python's `**`: it binds tighter than `*` and a leading minus and is right associative, so `-2^2` is `-4` and `2^3^2` is `512`.
A dyadic scope with one parameter is curried, `\\ a -> ...`: the body is a monadic tacit function
applied to the second argument, and needs no `\` after `->`: `\\ trees -> keep,trees sum`.

`lambda` (formatted `λ`) starts a placeholder lambda that runs to the end of the current scope, like `\`.
Its placeholders are `_x` (`𝕩`), the first argument, `_y` (`𝕪`), the second, and `_z` (`𝕫`), the third. Its head says what the body is:
- `lambda` takes a value expression of `_x` and is monadic: `lambda _x+1`.
- `lambda lambda` takes a value expression of `_x` and `_y` and is dyadic: `lambda lambda _x _y |> couple`.
- `lambda\` takes a monadic function of `_x` (a primitive, HOF or combinator expression), applied to the second argument: `lambda\ add,_x mul,2`.
- `\lambda` takes a monadic function of `_y`, applied to the first argument: `combinations = \lambda Tuples.comp,_y less`, so `combinations,3` gives the 3-combinations.
- `lambda\\`, `\lambda\` and `\\lambda` are triadic: each takes a dyadic function of `_x`, `_y` or `_z`, applied to the other two arguments in order.
  Only monadic and dyadic functions combine, so a triadic function must have its first argument bound with `^` or its last with `,`:
  with `f = \\lambda sub mul,_z`, `f,10` is `x y -> (x-y)*10` and `f^10` is `y z -> (10-y)*z`.
  Both can be bound at once, in argument order: `f,a,b` is `x -> f(x, a, b)` and `f^a^b` is `x -> f(a, b, x)`,
  so `f,10,3` is `x -> (x-10)*3`. In the argument of `^`, a following `^` binds the next argument; write a power as `f^(2^3)`.
`lambda\`, `\lambda`, `lambda\\`, `\lambda\` and `\\lambda` are written without a space. Placeholder lambdas do not nest.
A `_` after a name or number is a strand separator, so strand placeholders as `_x__y` (formatted `𝕩_𝕪`).
`arg1 arg2 |> ...`  is call syntax for tacit expressions.
`:>` provides default arguments to tacit main function `arg1 arg2 :> ...`

 For Advent of Code, there are superposition operators `fn1**fn2`, `constant1***constant2` to compute both parts in one expression.

`Focus` is a setter: `Focus,i f` applies `f` to the part of its argument that `pick,i` selects and puts the result back:
`Focus,1 sq` on `[1 2 3]` is `[1 4 3]`. In an index, `:` selects a whole axis, so `Focus,[: 1] reverse` reverses the second column of a matrix.
`pickor` is `pick` with a fallback, its third argument, for an index out of range; being triadic it is used with the fallback bound: `pickor,99` on `[1 2 3]` and `5` is `99`, on `[1 2 3]` and `1` is `2`, and `pickor,5,99` on `[1 2 3]` is `99`.

`pad` extends the leading dimensions of an array to at least a shape with a scalar fill; its arguments are array, shape and fill, and the fill must be bound.
`pad,[4],0` on `[1 2]` is `[1 2 0 0]`. A negative size pads on the left: `pad,[-4],0` gives `[0 0 1 2]`, and `pad,[3 -4],0` adds rows below and columns to the left of a matrix.
A shape of rank 2 instead gives a `start end` pair for each leading axis, the number of cells to add before and after it, and a negative amount trims: `pad,[1_2],0` on `[1 2 3]` is `[0 1 2 3 0 0]`, `pad,[1_-1],0` is `[0 1 2]`, and `pad,[1_0 -1_1],9` adds a row of `9`s above a matrix, drops its first column and adds a column of `9`s at the end.
`rotate` rotates each trailing vector left: `rotate,1` on `[1 2 3 4]` is `[2 3 4 1]` and `rotate,-1` is `[4 1 2 3]`. A vector of amounts rotates that many trailing axes, so `rotate,[1 2]` rotates a matrix's rows by 1 and its columns by 2.
`rotate.vec`, `rotate.mat`, `rotate.block` and `rotate.cell` rotate the axis before their components (with a vector of amounts, the last rotates that axis and the others the axes before it): `rotate.vec,1` on `[1_2 3_4 5_6]` is `[3_4 5_6 1_2]`. For several rotations of one array, use `Table.whole.vec rotate` (see `Table`).
`rotate.fill` shifts in a scalar fill, its third argument, instead of wrapping: `rotate.fill,1,0` on `[1 2 3 4]` is `[2 3 4 0]`.
`tile` repeats an array along its axes, its shape multiplied by the repeats: `tile,3` on `[1 2]` is `[1 2 1 2 1 2]`, and `tile,[2 3]` on a 2×2 matrix is 4×6. Fewer repeats than axes tile the trailing axes; more add leading axes.
`difference` is set difference on scalars: the items of each trailing vector of its first argument that are nowhere in its second, in order and keeping duplicates. `difference,[1 3]` on `[5 1 2 3 1 4]` is `[5 2 4]`. Every trailing vector must keep the same number of items.
`canonicalize.intervals` merges half-open intervals `[start, end)`, the rows of an `n×2` matrix, into the fewest disjoint intervals covering the same points, sorted by start. The rows need not be sorted; overlapping and touching intervals merge, empty ones (`start = end`) are dropped, and `start > end` is an error. `canonicalize.intervals` on `[[8 9] [1 4] [2 3] [3 6] [6 7]]` is `[[1 7] [8 9]]`. Leading axes are batched, and each batch must merge to the same number of intervals.
`transpose` reorders axes by a permutation with one entry per axis: axis `i` of the result is axis `p[i]` of the argument, so `transpose,[1 0]` transposes a matrix and `transpose,[1 2 0]` moves the first axis of a rank 3 array to the end. Under `ApplyUnder` it is undone by the inverse permutation.
`slice` is the getter: `slice,[: 1]` returns the second column of a matrix.
An index of rank 2 gives a `start end` range for every axis (one row per axis, exactly as many rows as the array has axes) and keeps every axis: `slice,[1_3 0_2]` is rows 1 and 2, columns 0 and 1. The end is exclusive, a negative bound counts from the end, and `:` is an open bound: `slice,[1_: :_-1]`.

`all_equal` reduces each row to whether its elements are all the same; rows of length 0 or 1 are all equal.
`all_equal.vec` compares the vectors along the preceding axis: `all_equal.vec` on `[1_2 1_2]` is `1`.

`take,n` and `drop,n` work on each trailing vector (on a tuple, its elements); a negative `n` counts from the end: `take,2` on `[1_2_3 4_5_6]` is `[1_2 4_5]`.
`take.vec` and `drop.vec` work on the vectors along the preceding axis, and `take.block` and `drop.block` on the leading axis.
`reverse.vec` reverses the order of the vectors along the preceding axis, and `reverse.block` reverses the leading axis: `reverse.block` on `[1_2 3_4]` is `[3_4 1_2]`.

`Unc` is uncurry. `Uny` is the unsnoc version. `Unj` (unjoin) is `Unc` without squeezing: both parts keep the split axis, so `Unj.vec` on shape `{n,2,2}` gives two arrays of shape `{n,1,2}`. `Join` is the W combinator.  `Flip` reverses arguments of dyadic function.

Supported types are f64 values, multidimensional f64 arrays, and tuples. 
Strings are f64 code points. `debug.str`, `Debug.str` will print them as strings.
`Debug f` prints the arguments and result of `f`; `Debug.shape f` prints only their shapes; `Debug.str f` prints them as strings.
`.x`, `.y` and `.o` pick one of them: `Debug.x.str f` prints only the first argument as a string, `Debug.y.complex f` the second as complex numbers, `Debug.o.shape f` only the result's shape. `.xy`, `.xo` and `.yo` pick two of them: `Debug.xy.shape f` prints the shapes of both arguments. Suffixes apply left to right, so `Debug.str.o.shape f` prints the arguments as strings and the shape of the result.
`# Display.string` on a line of its own prints the program's results as strings, as `debug.str` does.
Complex numbers are `re im` pairs along a trailing axis of length 2. `debug.complex` and `Debug.complex f` print them as Uiua does (`[1+2i 3-i ¯2.5i 4]`, with a `ℂ` marker when every element looks real: `[ℂ 1 2]`), and `# Display.complex` prints the program's results that way.
`debug.vec`, `Debug.vec f` and `# Display.vec` print each trailing vector as a strand: shape `{2,3}` prints as `[1_2_3 4_5_6]`.
`print` is dyadic: it prints its second argument as a string and returns its first, so `print,"msg"` logs `msg` and passes its argument through.
`Dump f` is the identity, but first prints `f` of its argument: `Dump length` logs the length and passes the argument through. `Dump.str`, `Dump.complex`, `Dump.vec` and `Dump.shape` print `f`'s result in those formats.
`Print,"msg" f` prints `msg` each time it is called, then calls `f`.
`Assert f` is the identity, but first calls `f` on its argument and fails, printing the argument and the condition, unless every element of the result is non-zero: `Assert (length less,3) sum`.

`Diskcache f` is `f` cached between runs. The key is the sha256 of the source text of `f` as written, the input data and the input shapes (both inputs when `f` is dyadic); the result is stored in `.anathamecache/<key>`.
It keeps the two most recently used results (an LRU cache of capacity 2): a hit refreshes the file's modification time, and a miss deletes every file but the most recently used before writing.
Only the text of the operand is hashed: in `Diskcache helper`, editing the definition of `helper` does not invalidate the cache, `Diskcache (...)` with the code inline does.
Anathame will eventually support all of uiua's builtins. Uiua's range is renamed iota.
Unlike Uiua and BQN which are leading axis, Anathame is trailing axis.
Dyadic pervasives broadcast like numpy: shapes align on trailing axes and length-1 axes stretch to match.
`couple` pairs its arguments componentwise along a new trailing axis and broadcasts the same way:
`[1 2 3] [4 5 6] |> couple` is `[1_4 2_5 3_6]`, and `1 [2 3 4] |> couple` or `[1] [2 3 4] |> couple` is `[1_2 1_3 1_4]`.
`couple.vec` pairs whole vectors instead (`[1 2] [3 4] |> couple.vec` is `[1_2 3_4]`), and `couple.mat` whole matrices; their frames broadcast.
`join` concatenates two arrays of the same rank along their last axis: `[1 2] [3 4] |> join` is `[1 2 3 4]` and `[1_2 3_4] [5_6 7_8] |> join` is `[1_2_5_6 3_4_7_8]`; the frames before that axis broadcast.
`join.vec` and `join.mat` concatenate along the axis before the vectors or matrices (`[1_2 3_4] [5_6 7_8] |> join.vec` is `[1_2 3_4 5_6 7_8]`), and `join.block` along the leading axis, as Uiua's `join`.
`adjoin` adds a component to the other argument, along the axis before its components. As with `join`, plain `adjoin` has scalar components: one argument is a scalar, added at the end (or start) of each trailing vector of the other: `[1 2 3] 4 |> adjoin` is `[1 2 3 4]`, `4 [1 2 3] |> adjoin` is `[4 1 2 3]` and `[1_2 3_4] 0 |> adjoin` is `[1_2_0 3_4_0]`.
`adjoin.vec` and `adjoin.mat` add a vector or matrix: an argument of that rank or less (a lower rank repeats to fill a component) is added across the frame of the other: `[1_2] [3 4] |> adjoin.vec` is `[1_2 3_4]`, `[1_2] 0 |> adjoin.vec` is `[1_2 0_0]` and `[[1_2] [3_4]] 0 |> adjoin.vec` is `[[1_2 0_0] [3_4 0_0]]`.
`adjoin.block` adds a component of rank one less than the other argument along its leading axis, as Uiua's `join` does with a row: `[1_2 3_4] [5 6] |> adjoin.block` is `[1_2 3_4 5_6]`.
The standard library's `prepend` (and `cons`) is `Flip adjoin.comp`: `prepend,0` on `[1 2 3]` is `[0 1 2 3]`.
`unsqueeze,i` inserts a length-1 axis at position `i`, as numpy's `expand_dims`; a negative `i` counts from the end: `unsqueeze,0` on shape `{2,3}` gives `{1,2,3}` and `unsqueeze,-1` gives `{2,3,1}`.
`fixrank,r` prepends length-1 axes to its argument until its rank is `r`; a rank already `r` or more is left as is: `fixrank,3` on shape `{2,3}` gives `{1,2,3}`.
`tally,y` is the length of axis `y` of its argument, elementwise over `y`; a negative `y` counts from the end, and an axis that does not exist has length 1: on shape `{2,3}`, `tally,1` is `3`, `tally,-2` is `2` and `tally,[0 2]` is `[2 1]`.
`antiformat,f` is Uiua's un format string: it matches a string against the format string `f`, whose `_` are holes, and returns what fills them. Each capture that parses as a literal becomes a number or array, any other stays a string; a single capture is returned as is, several of one shape are stacked, others form a tuple: `"1 to 3" |> antiformat,"_ to _"` is `[1 3]`. A `*` in `f` matches like a hole but is not captured, to skip a prefix or suffix: `"1 at B" |> antiformat,"_ at *"` is `1` and `"A at 2" |> antiformat,"* at _"` is `2`. `antiformat.empty,f` returns the empty array `[]` instead of failing when the string does not match.
`format,f` is Uiua's format string and the inverse of `antiformat`: it fills the `_` holes of `f` with the elements of a tuple or the rows of an array, or with its whole argument when `f` has one hole. A scalar is written as a number, a vector as the string of its code points: `[1 3] |> format,"_ to _"` is `"1 to 3"`. `format.braces,f` uses `{}` as the hole instead of `_`, for strings that contain `_`: `[1 3] |> format.braces,"{} to {}"` is `"1 to 3"`. A `{s}` hole writes a scalar as the character of its code point rather than as a number: `[72 105] |> format.braces,"{s}{s}"` is `"Hi"`.
`antisplit,d` is the inverse of `split,d`: it joins the elements of a tuple or the rows of an array with the delimiter `d` between them: `["ab" "cd"] |> antisplit,@,` is `"ab,cd"`. `ApplyUnder` undoes `split,d` with it: `ApplyUnder (Each reverse) split,@,` on `"ab,cde"` is `"ba,edc"`.
`inv` takes the reciprocal of each element (`[2 4] |> inv` is `[0.5 0.25]`); `inv.mat` instead inverts each trailing 2x2 or 3x3 matrix (`[1_2 3_4] |> inv.mat` is `[¯2_1 1.5_¯0.5]`).
`pseudoinverse` is the Moore–Penrose pseudoinverse of each trailing m×n matrix, an n×m matrix (computed by SVD; singular values below max(m,n)·ε·σ_max count as zero): `[1_2 2_4] |> pseudoinverse` is `[0.04_0.08 0.08_0.16]`.
`round` rounds each element to the nearest integer, halves away from zero (`[1.5 ¯2.5 0.4] |> round` is `[2 ¯3 0]`).
`radical` is the radical (square-free kernel) of each element, the product of its distinct prime factors (`[72 1000 30 1 0] |> radical` is `[6 10 30 1 0]`); elements must be non-negative integers, and 0 stays 0.
`power` raises `x` to the power `y` elementwise (`2 [1 2 3] |> power` is `[2 4 8]`).
`log` is the logarithm of `x` in base `y` elementwise (`[8 9] [2 3] |> log` is `[3 2]`).
`ApplyUnder` undoes `log,b` with its anti inverse `Flip,b power` (`b` raised to the result), and `Flip,b power` with `log,b`: `ApplyUnder add,1 log,2` on `[4 8]` is `[8 16]`.
`power.mat` is the matrix power by repeated squaring: `A k |> power.mat` is A^k for each trailing square matrix of `A`, with `k` a non-negative integer.
`mul.mat` and `power.mat` take a semiring suffix: `.boolean` (or, and), `.tropical` (min, add), `.arctic` (max, add), `.bottleneck` (max, min) and `.minmax` (min, max). For example `A k |> power.mat.tropical` gives the shortest paths that use exactly `k` edges.
Explicit axis selection is done with `.component` syntax.
`.rows`/`.vec`, `.mat`/`.grids` we eventually want to support complex numbers and quaternions.
`.blocks` is a component of rank N-1 (vector of blocks). `.cells` is a compoent of rank N-2 (matrix of cells)
