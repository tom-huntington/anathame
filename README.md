# Anathame

A glyphless tacit array programming language.

Program tacitly using Lisp like syntax with implicit opening and closing brackets.
`|` is an closing bracket with implicit opening bracket at current scope start.
Which combinator is specified infix `|comb`
```
a |comb1 b c |comb2 d = comb2(comb1(a b c) d)
```

`\` is an opening bracket with implicit closing bracket at current scope end.
```
a |comb1 \ b |comb2 c = comb1(a comb2(b c))
```

The arity of a scope must be declared. `()` is a monadic scope, `{}` is dyadic.
`\` is monadic, `\\` is dyadic. Each combinator `|comb` has unqiue arity.

Higher order functions have Haskell's call syntax.
Monadic high order functions are capitialized and consume one argument to right: `Reduce add`.
Dyadic high order functions are title case and consume two arguments to right `InnerProduct mul add`.

No raw loops. `Reduce` is Haskell's foldl1, `Partials` is scanl1.
Empty arrays for Monoids are supported. The binary monoids `and` `or` short circuit. 
`Scan` and `Fold` return a binary function that takes a seed.
One cannot do without `Mapaccum`, signature `(a -> b -> (a,c)) -> a -> [b] -> [c]`.
Building `a -> b -> (a,c)` tacitly is sometimes difficult so we have `~>` "coroutines"
which can be inserted into a tacit expression computing `a -> b -> c` to yeild an intermediate result.
`Recurse` a triadic HOF for structured recursion https://www.uiua.org/docs/recur.

`->` is a lambda. The body can be a value expression (c sytnax is supported)
or a tacit function expression (curried into a dyadic function).
`arg1 arg2 |> ...`  is call syntax for tacit expressions.
`:>` provides default arguments to tacit main function `arg1 arg2 :> ...`

 For Advent of Code, `fn1 ** fn2`, `constant1 *** constant2` allow us to compute both parts in one expression. 

`Unc` is uncurry. `Uny` is the unsnoc version. `Self` is the W combinator.  `Flip` reverses arguments of dyadic function.

Supported types are f64 values, multidimensional f64 arrays, and tuples. 
Strings are f64 code points. `log.str`, `Log.str` will print them as strings.
Anathame will eventually support all of uiua's builtins.
Unlike Uiua and BQN which are leading axis, Anathame is trailing axis.
Explicit axis selection is done with `.component` syntax.
`.rows`/`.vec`, `.mat`/`.grids` we eventually want to support complex numbers and quaternions.
`.blocks` is a component of rank N-1 (vector of blocks). `.cells` is a compoent of rank N-2 (matrix of cells)
