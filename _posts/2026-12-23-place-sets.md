---
layout: post
title: "Experimenting with Place Sets"
description: "Borrowing Carbon's model for lifetime checking in C++"
category: c++
tags:
 - lifetime
pubdraft: yes
---

I've never written about lifetime safety before. It's just never been a particular priority of focus. But I thought with the end of the year, I'd devote a bit of time to doing some experimentation. Even if, like me, you work in a domain where there simply is no such thing as malicious input and thus security is not really a concern, lifetime-related bugs are still a very real, serious, costly, and annoying problem.

## Background

How do we catch dangling pointers in C++? There has been a bit of work on this topic over the years.

### Rust and Safe C++

Rust demonstrably solves this problem by way of a combination of lifetime annotations and mutual exclusion of references — you can have multiple immutable references to an object or exactly one mutable reference, but not both. Sean Baxter did some incredible work [implementing this in Circle](https://safecpp.org/draft.html) a couple years ago now, demonstrating that it is a viable approach. The nice thing about this model is that it very clearly works in practice, we don't really have to worry about _proving_ that it's viable.

The downside of the Rust model is not really a question of lifetime annotations. Rather, it's the fundamental problem that we're just not used to having mutual reference exclusion as a rule. And a lot of idiomatic (and not even unsafe) C++ just relies on having multiple mutable references to the same object. Indeed, that is our entire iterator model! Basically everything in `<algorithm>`! The consequence would have to be a _significant_ redesign of a lot of libraries. Now, it's not like you *cannot* have good, ergonomic libraries inside of this model (indeed, I think in general Rust is overwhelmingly more ergonomic than C++). But suddenly acquiring such a restriction after a language has been around for many years is a lot of friction.

It's certainly arguable that that friction is *worth it*. But I've always had the perspective that just because Rust does it this way and it works, doesn't mean that there can't be another way that also works that is closer to supporting idiomatic C++. I just had no idea what such a hypothetical "another way" might look like.

### Profiles

We also have another potential design in the invalidation profile ([P4417](https://wg21.link/p4417), [P4418](https://wg21.link/p4418)), which is the profiles approach to preventing dangling pointers.

The problem is that the design is trying to solve this problem using only `const`, `[[not_invalidating]]`, `[[owner]]`, and strictly local per-function analysis. It is lacking important concepts that are necessary for this problem:

* ownership vs dependency. In the design, `std::span<int>` and `std::vector<int>` are both considered containers (i.e. owning), while `std::unique_ptr<int const>` is not (i.e. non-owning).
* return origins (e.g. `[[clang::lifetimebound]]`), so returning any `T const&` or `T&&` parameter is banned outright.
* cross-parameter aliasing effects

Sean wrote [a paper](https://www.circle-lang.org/draft-profiles.html#inferring-aliasing) which had in it three short examples, with different aliasing properties:

```cpp
// i and j must always alias. They must refer to the same container.
void f1(std::vector<int>::iterator i, std::vector<int>::iterator j) {
  // If i and j point into different vectors, you have real problems.
  std::sort(i, j);
}

// vec must not alias x.
void f2(std::vector<int>& vec, int& x) {
  // Resizing vec may invalidate x if x is a member of vec.
  vec.push_back(5);

  // Potential use-after-free.
  x = 6;
}

// vec may or may not alias x. It doesn't matter.
void f3(std::vector<int>& vec, const int& x) {
  vec.push_back(x);
}
```

The invalidation profile makes no attempt to differentiate between these three. Indeed, it outright rejects [this function definition](https://compiler-explorer.com/z/dhda7xzq8) (even with `std::no_dangling`):

```cpp
auto get_x(int const& x, int const& y) -> int const& {
    return x; // error: returning a pointer or container that may hold
              // a pointer to a local, not permitted under the 'std::invalidation'
              // profile (wrap in 'std::no_dangling' if this is provably safe)
}
```

Not very impressive. Moreover, this can't be provably safe anyway, it depends on how it's called and how the result is used.

## Brief Introduction to Place Sets

A few months ago, a good friend of mine, Faisal Vali (the inspiration behind the Dos Equis' Most Interesting Man in the World), pointed out a new development to me. Carbon has a new model for doing lifetime safety which they call [place sets](https://github.com/carbon-language/carbon-lang/blob/trunk/docs/design/safety/README.md#temporal-safety) ([proposal #8118](https://github.com/carbon-language/carbon-lang/blob/trunk/proposals/p008118-memory-safety-intro.md)). Chandler Carruth talked about it at [NDC Toronto](https://www.youtube.com/watch?v=WJl4ftb5Fxg) ([slides](https://chandlerc.blog/slides/2026-memory-safety-deep-3/#/)).

The short pitch (and I'm not going to really attempt to do a thorough explanation here) is as follows. The checker tracks several distinct compile-time concepts:

* **place**: a compile-time name for an object or subobject.
* **owned region**: logical storage owned by an object that can expire independently of the owner itself (e.g. `vector<int>`'s allocation)
* **place sets**: the set of places a pointer might point to at a program point.

There is a series of annotations that we can put on containers that define regions, whether they're disjoint, and when (and how) they are invalidated by certain operations. A pointer must point to a live place, and the checker rejects code that isn't provably safe.

What I found especially appealing about this model is that it supports mutable aliasing. So while the model itself is certainly more complex than the Rust lifetime/mutual exclusion model, that complexity is actually essential. After all, the C++ lifetime story is pretty complicated, so it shouldn't be surprising if a model that tries to meet it where it is ends up being complicated.

Since it's the end of the year, I thought I'd try to do an experiment: see if I can get an implementation of Carbon's place sets model working in Clang with C++ directly, and to see what kinds of errors it could diagnose.

> To be more precise: my experiment is a model inspired by Carbon's place sets model. I didn't add the `^p` place syntax that Carbon does, I'm doing everything via attributes [^minimal].
{:.prompt-info}

Turns out, quite a lot! What follows for the remainder of this post is a series of examples escalating in complexity, hopefully demonstrating the value of place sets as a model worthy of further investment. Certainly more so than the invalidation profile. Importantly, none of the application examples will have any lifetime annotations (the checker infers them from visible definitions), while my libc++ does have some of its types annotated [^which].

## 1. Before and After

What's the difference between these two functions?

```cpp
using V = std::vector<int>;

auto before(V& v, int& x) -> void { x = 6; v.push_back(5); }
auto after (V& v, int& x) -> void { v.push_back(5); x = 6; }
```

Same signature, but very different requirements on the relationship between `v` and `x`.

```cpp
auto calls() -> void {
    V v = {1};
    V w = {2};
    before(v, v[0]); // OK
    after(w, v[0]);  // OK
    after(v, v[0]);  // error: lifetime check: argument may be invalidated before use
}
```

If `v.push_back` reallocates, that would invalidate `x`, so assigning to it `after` the `push_back` would be using a dangling reference. This is exactly Sean's `f2` example from earlier. With place sets, we can [distinguish](https://compiler-explorer.com/z/61j411chv) these two cases and get the error on precisely the problematic line.

The contract that we infer is:

```
before: invalidates(v.elements)
after:  invalidates(v.elements), survives(x, invalidates(v.elements))
```

Both invalidate the region `v.elements`, but `after` also requires the place `x` to survive that invalidation. Which of course it cannot if `x` is in that region. But it's pretty cool that `before(v, v[0])` is accepted — that call does not cause issues. The Rust/Safe C++ model of exclusive mutable references would reject that call too.

## 2. Which Argument Did I Return?

Probably the [simplest lifetime example](https://compiler-explorer.com/z/WPoqr8x51) would be simply returning one of the arguments:

```cpp
auto get_x(int const& x, int const& y) -> int const& { return x; }
auto get_y(int const& x, int const& y) -> int const& { return y; }
auto my_min(int const& x, int const& y) -> int const& { return y < x ? y : x; }

auto choose(int i, int j) -> void {
    auto& a = get_x(i, 42);
    auto& b = my_min(i, j);
    auto& c = get_y(i, 42);
    int ok1 = a;
    int ok2 = b;
    int bad = c; // error: use of invalidated dependency
}

auto choose_min_temp(int i) -> void {
    auto& d = my_min(i, 42);
    int bad = d; // error: use of invalidated dependency
}
```

We infer the contract here that `get_x` has `returns_from(x)`, `get_y` has `returns_from(y)`, and `my_min` is the union of both — `returns_from(x, y)`. As a result, just because we bind a temporary to a reference, doesn't _necessarily_ mean that the returned reference is unusable. It is if we happen to depend on that argument (as in `c` and `d`), but fine otherwise!

As mentioned earlier, the invalidation profile simply rejects all of this. And `my_min` here is really just `std::min<int>`.

## 3. Meet the New Place Set, Not the Same as the Old Place Set

With apologies to the Who.

Consider [this example](https://compiler-explorer.com/z/3GdxYao6G):

```cpp
auto pairs(bool c) -> void {
    std::vector<int> a = {1, 2};
    std::vector<int> b = {3, 4};
    std::vector<int>& r = c ? a : b;
    std::fill(r.begin(), r.end(), 0); // OK: same selected sequence

    auto first = c ? a.begin() : b.begin();
    auto last  = c ? b.end()   : a.end();
    std::fill(first, last, 0); // error: cannot prove arguments belong
                               // to the same sequence
}
```

In both calls to `std::fill`, every iterator has the exact same place set: `{a.elements, b.elements}`. And all four iterators are certainly live! Checking whether two sets overlap, or even whether they are equal, is actually insufficient. The checker also has to track a separate sequence identity: `r` is one stable selection, so `r.begin()` and `r.end()` share an identity. On the other hand, `first` and `last` were chosen independently, so they don't.

Now compare Sean's `f3` (`push_back`) [with `variant::emplace`](https://compiler-explorer.com/z/qr973Yv3x):

```cpp
auto append_vs_emplace() -> void {
    std::vector<int> a = {42};
    a.push_back(a[0]); // OK: constructs the new element before relocating

    std::variant<int, std::vector<int>> v;
    auto& first = v.emplace<1>(1, 42);
    v.emplace<0>(int(first[0])); // OK: reads the int before destroying alternative 1

    auto& second = v.emplace<1>(1, 42);
    v.emplace<0>(second[0]); // error: construction argument may be invalidated
}
```

Just... think about that example for a few minutes. `second[0]` forwards an `int&` into `emplace<0>`, which destroys the old `vector` before reading that `int&` to construct the `int` (whereas `int(...)` loaded the value first). This differs from `vector::push_back`, which constructs the new element first before relocating. The checker understands the difference between these three cases and only flags the third.

## 4. Where's the Offending Line?

Let's have some [fun with loops](https://compiler-explorer.com/z/Ks3acs49f):

```cpp
auto clear_it(std::vector<int>& v) {
    return [&v](int& x) { x = 42; v.clear(); };
}

auto callbacks() -> void {
    std::vector<int> a = {1, 2, 3};
    std::vector<int> b = {4, 5};

    std::for_each(a.begin(), a.end(), [&](int& x) {
        x += a.front(); // OK: mutable aliasing without invalidation
        ++a.front();
    });
    std::for_each(a.begin(), a.end(), clear_it(b)); // OK: clears an independent vector
    std::for_each(a.begin(), a.end(), clear_it(a)); // error: callback may invalidate a dependency
}
```

This is an interesting example:

* The first `for_each` mutates `a.front()` while holding a mutable `int&` into `a`. Mutable aliasing without invalidation, but it doesn't cause issues here.
* The second and third calls pass two closures of the _same type_, the only difference is which `std::vector` each captures.
* The actual `clear_it` callback doesn't touch `x` after `v.clear()`. Where is the invalidation? Within the `std::for_each` loop, which is where clang's error directs us to:

    ```
    <source>:18:5: error: lifetime check: callback may invalidate a dependency used after invocation
    18 |     std::for_each(a.begin(), a.end(), clear_it(a)); // error: callback may invalidate a dependency
        |     ^
    /cefs/0d/0df6d27bd770b1a707119911_clang-barry-clang-trunk-20261224/bin/../include/c++/v1/__algorithm/for_each.h:45:31: note: dependency must survive the callback for this use
    45 |   for (; __first != __last; ++__first)
        |                               ^
    ```

## 5. Peter Dimov is a Steely-Eyed Missile Man

A good person to talk to if you want an endless stream of programs less than 10 lines long which will nevertheless break your faith in humanity is Peter Dimov. [This one](https://compiler-explorer.com/z/6Ks3dYzrz) comes from him:

```cpp
using Var = std::variant<int, std::vector<int>>;

auto visit_and_inc(Var& v, int& x) -> void {
    v.visit([](auto& e) {
        if constexpr (requires { e.clear(); })
            e.clear();
    });
    ++x;
}

auto peter() -> void {
    Var v;
    auto& n = v.emplace<0>(42);
    visit_and_inc(v, n);    // OK: clearing the vector arm can't kill alternative 0
    auto& w = v.emplace<1>(1, 42);
    visit_and_inc(v, w[0]); // error: callback may invalidate a dependency
}
```

That lambda does different things if our `variant` is holding an `int` (nothing) vs a `vector<int>` (invalidates the allocation). We know that `vector<int>` allocation is disjoint from the `variant` alternative (specifically we know that `n` lives in `v.alternatives[0]` whereas the `vector` arm only destroys `v.alternatives[1].elements` — a completely different region!), so the first call is safe, while the second is decidedly not.

Moreover, assignment and emplace have [different properties too](https://compiler-explorer.com/z/be3oThaaq):

```cpp
auto f_emplace   (Var& v, int& x) -> void { v.emplace<0>(5);        ++x; }
auto f_assign_int(Var& v, int& x) -> void { v = 5;                  ++x; }
auto f_assign_vec(Var& v, int& x) -> void { v = std::vector<int>{}; ++x; }

auto variant_assign_ok() -> void {
    Var v;
    int& n = v.emplace<0>(1);
    f_assign_int(v, n); // OK! If v already holds int, v = 5 assigns in place.
}

auto variant_emplace_bad() -> void {
    Var v;
    int& n = v.emplace<0>(1);
    f_emplace(v, n); // error: argument may be invalidated before use
}

auto variant_assign_vec_bad() -> void {
    Var v;
    auto& w = v.emplace<1>(1, 42);
    f_assign_vec(v, w[0]); // error: argument may be invalidated before use
}
```

## 6. Pop Quiz, Hot Shot

Let's consider this function:

```cpp
using T = /* ... */;

auto& grow(std::vector<T>& v) {
    #ifdef ONCE
    auto& x = v[0];
    #elifdef TWICE
    auto& x = v[0][0];
    #endif

    #ifdef RESERVE
    v.reserve(v.capacity() + 1);
    #elifdef CLEAR
    v.clear();
    #endif

    return x;
}
```

For `T` in `{std::vector<int>, std::string, std::string_view}`, which combinations of operations are actually okay? [The correct answer](https://compiler-explorer.com/z/PTEGsM1nM) is:


| Type of `v` | `v[0]` across `reserve` | `v[0][0]` across `reserve` | `v[0][0]` across `clear` instead |
|---|---|---|---|
| `vector<vector<int>>` | ❌ | ✅ | ❌ |
| `vector<string>` | ❌ | ❌ | ❌ |
| `vector<string_view>` | ❌ | ✅ | ✅ |

For a `vector<vector<int>>`, moving `v[0]` (e.g. what might happen with a call to `reserve`) still preserves `v[0][0]`. For `vector<string>`, that isn't true, because of the small string optimization — you don't necessarily get reference stability across moves. But for `vector<string_view>`, the underlying `string_view`s don't own the allocation anyway, so it doesn't matter if the outer `vector` moves it or wipes it.

As you can see, the place set model allows us to differentiate these very subtly different cases.

## 7. Our Own Shell Game

Let's just keep [moving allocations around conditionally](https://compiler-explorer.com/z/xe6h1fTx3) and see what happens:

```cpp
using V = std::vector<int>;

auto maybe_move(V& a, V& b, bool c) -> void {
    if (c) {
        b = std::move(a);
    }
}

auto move_away(V& a, V& b, V& d, bool c) -> void {
    if (c) {
        b = std::move(a);
    } else {
        d = std::move(a);
    }
}

auto follow_storage(bool c) -> void {
    V a = {1};
    V b = {2};
    int& x = a[0];
    maybe_move(a, b, c);
    ++x;            // OK: alive on both branches!
}

auto clear_possible_owner(bool c) -> void {
    V a = {1};
    V b = {2};
    int& x = a[0];
    maybe_move(a, b, c);
    b.clear();
    ++x;            // error: use of invalidated dependency
}

auto clear_vacated_owner(bool c) -> void {
    V a = {1};
    V b = {2};
    V d = {3};
    int& x = a[0];
    move_away(a, b, d, c);
    a.clear();      // OK: a's old buffer moved to either b or d
    ++x;            // OK!
}
```

After `maybe_move(a, b, c)`, we know that `x` survives if *neither* `a` nor `b` is cleared. Alternatively, it dies if *either* `a` or `b` is cleared — which is what happens.

On the other hand, after `move_away(a, b, d, c)`, `a` *definitely* no longer owns `x`'s buffer. So `a.clear(); ++x;` is accepted.

## 8. Whose String Is It Anyway?

We're getting to the bottom of our scroll bar, so the examples need to get progressively more exciting.

What if we're trying to split a string with a function template, and different specializations have [different lifetime contracts](https://compiler-explorer.com/z/TWqhccq3P):

```cpp
template<class Part>
auto split_as(std::string_view input, char delim) -> std::vector<Part> {
    std::vector<Part> result;
    while (true) {
        auto pos = input.find(delim);
        result.emplace_back(input.substr(0, pos));
        if (pos == input.npos) {
            return result;
        }
        input.remove_prefix(pos + 1);
    }
}

auto tokens() -> void {
    std::string s = "red,blue";
    auto views    = split_as<std::string_view>(s, ',');
    auto copies   = split_as<std::string>(s, ',');
    auto literals = split_as<std::string_view>("red,blue", ',');
    s.clear();

    char ok1 = copies[1][0];   // OK: owns its characters
    char ok2 = literals[1][0]; // OK: string literal has static storage
    char bad = views[1][0];    // error: use of invalidated dependency
}

auto split_temp() -> char {
    auto parts = split_as<std::string_view>(std::string("red,blue"), ',');
    return parts[1][0]; // error: use of invalidated dependency
}
```

`split_as<std::string>` returns owned copies, so no lifetime concerns there. But `split_as<std::string_view>` infers that what it's returning is tied to the same lifetime as `input`. Which, for string literals, is static storage duration (hence no problem with `literals`) but if we're actually passing in a local `std::string`, we track that — and thus know that `s.clear()` invalidates the contents of `views`.

In Rust, this is cleanly expressed as two different functions:

```rust
fn split(s: &str) -> Vec<&str> { ... }
fn split_copy(s: &str) -> Vec<String> { ... }
```

But we can infer this all in one go.

## 9. Living on Borrowed Time

In Ranges, we try to infer lifetime from value category, which we know [is insufficient](https://compiler-explorer.com/z/Tod13a71c):

```cpp
using V = std::vector<int>;
using S = std::span<int const>;

auto find_two() -> void {
    V v = {1, 2, 3};
    auto a = std::ranges::find(V{1, 2, 3}, 2);    // std::ranges::dangling
    auto b = std::ranges::find(S(v), 2);          // S::iterator (live)
    auto c = std::ranges::find(S(V{1, 2, 3}), 2); // S::iterator (dangling!)

    int now  = *std::ranges::find(S(V{1, 2, 3}), 2); // OK: temp V lives to the semicolon
    int good = *b;                                   // OK: v is still alive
    int bad  = *c;                                   // error: use of invalidated dependency
}
```

The library itself detects the misuse in `a`, so the type of `a` isn't `V::iterator` but rather it's `std::ranges::dangling`. This choice was to allow calls that would return a dangling iterator if what you really needed are the side effects of the algorithm. The `dangling` type itself isn't something you can do anything with anyway.

Similarly, the library itself detects that the rvalue `S(v)` is fine. `std::span` is a _borrowed range_, so we can return an iterator into it even if it gets destroyed. Hence the use in `b` is accepted and has no issues.

However, the library cannot differentiate between the `b` and `c` cases. Moreover, while the delayed read of `*c` in `bad` is, as the variable name suggests, bad (the temporary `vector` has already been destroyed), the immediate use via `now` is actually totally fine because the temporary `vector` lives through the end of the statement and we don't actually need it to last any longer than that.

## 10. But I Copied!?

Turns out that [just because we said copy](https://compiler-explorer.com/z/Ta16Kh9Yr) doesn't mean we copied:

```cpp
auto names(const std::vector<std::string>& src) -> std::vector<std::string_view> {
    std::vector<std::string_view> out;
    std::copy(src.begin(), src.end(), std::back_inserter(out));
    return out;
}

auto transfer() -> void {
    std::vector<std::string> a;
    a.emplace_back("cat");
    auto views = names(a);

    auto b = std::move(a);
    a.clear();
    char good = views[0][0]; // OK! Moving a moved the outer buffer, not "cat".

    b.reserve(b.capacity() + 1);
    char bad = views[0][0];  // error: use of invalidated dependency
}
```

Let's just trace what our lifetime checker inferred without a single annotation in user code:

1. `std::back_inserter(out)` depends on `out` (the vector object, not its elements).
2. `std::copy` resolves `*it = *first` through `back_insert_iterator`, follows `push_back` → `emplace_back`, sees the implicit `std::string → std::string_view` conversion, and infers for `names` that it's storing `src.elements.characters` into `result.elements`.
3. `auto b = std::move(a);` transfers the *outer* `vector<string>` buffer to `b`. Not a single `std::string` moved, so even for the 3-byte inline string `"cat"`, `a.clear()` leaves `views[0][0]` completely valid.
4. `b.reserve(...)`, on the other hand, may relocate the `std::string` elements themselves. Now `"cat"` *can* move inline, so `views[0][0]` needs to be rejected.

We just followed characters through `std::copy`, `back_inserter`, a returned container of views, an outer vector move, and an inner SSO reallocation. There and back again, a place set's journey indeed.

## 11. Law and Unordered

Here's another, more complex version of our [pop quiz](#6-pop-quiz-hot-shot) from earlier. Let's say we have this setup:

```cpp
using Rows = std::unordered_map<int, std::vector<int>>;

Rows m;
m[1].push_back(42);
auto it = m.find(1);
auto& v = it->second;
auto& x = v[0];
```

Now, different operations invalidate different subsets of `{it, v, x}`, and we [correctly](https://compiler-explorer.com/z/G6shEhhsP) handle each case:

| Operation | `it` | `v` | `x` |
|-|-|-|-|
| `m.rehash(100)` or `m.try_emplace(2)` | ❌ | ✅ | ✅ |
| `m.insert_or_assign(1, std::vector<int>{})` | ❌ | ✅ | ❌ |
| `v.clear()` | ✅ | ✅ | ❌ |
| `m.clear()` | ❌ | ❌ | ❌ |

The second row there is particularly impressive. `insert_or_assign()` invalidates `it` (since it can rehash) and invalidates `x` (since we might be overwriting that `vector`'s elements), but `v` itself survives and `v.push_back(1)` is still legal.

## 12. Finale: Pipe Dreams

Let's end our Advent of Place Sets on [this note](https://compiler-explorer.com/z/dWWYWvrYz), an example that probably everyone that has used Ranges in some form has been burned with:

```cpp
using Words = std::vector<std::string>;
using Views = std::vector<std::string_view>;

Words words = {"hello"};
auto refs = words
          | std::views::transform([](const std::string& s) -> const std::string& {
                  return s;
            });
auto copies = words
            | std::views::transform([](const std::string& s) {
                    return s;
              });

auto a = Views(std::from_range, refs);   // OK: views into words (invalidated if words grows!)
auto b = Views(std::from_range, copies); // error: stored dependency refers to a temporary element of the range
                                         // note: each 'std::string' is destroyed before the next is read
auto c = Words(std::from_range, copies); // OK: owns the new strings (survives words.clear()!)
```

`a` is a `vector<string_view>`, but each `string_view` refers into `words`, which is still alive. `c` is a `vector<string>`, so there's just no issue there at all. But `b` is a `vector<string_view>` where each `string_view` unintentionally refers to an already-destroyed temporary `string`.

Which is now a diagnosable error.

## Where To, Now?

At this point, as you can see, I've got a pretty decent collection of fairly complicated (though quite short self-contained) examples demonstrating that the Carbon place-set model is a promising direction for lifetime safety in C++ as well. None of the examples here even had any annotations visible — the lifetime contract on every function was inferred from its definition, based on annotations that I added to various standard library types.

The fact that these complex relationships are expressible in an implementation that is, at the moment anyway, entirely driven by about a dozen attributes, is pretty impressive and encouraging to me. There does seem like a there, there! But lemme ground the excitement a little bit. There are plenty of interesting, hard open problems here:

* virtual dispatch and type erasure: how do you bound what a `Derived` override may invalidate when `Base` can't even name it?
* interface stability vs. inference: inference is amazing for ergonomics obviously, but refactoring a function body shouldn't silently tighten a public API's lifetime contract. And separate compilation of function bodies is kind of important. Figuring out the minimal readable contract syntax for separate compilation / public boundaries is a real design question.
* there's much more C++ that I haven't even considered: `shared_ptr`, exception paths, concurrency. And testing on larger codebases to see what breaks and which attributes can be pruned.

Most importantly, the examples I've shown here — while complex and, in my opinion, quite impressive — are all still small and self-contained. I can annotate everything that I need to annotate. How does this design scale to a real codebase where I would have to be able to incrementally [^incr] adopt lifetime annotations?

Rust (and Safe C++) showed us that we can achieve lifetime safety is by giving up on mutable aliasing. Trying to avoid modeling lifetimes at all, as the invalidation profile does, is another approach — with predictable results. But Carbon's "place sets" suggest something different: perhaps we can actually get meaningful lifetime safety without abandoning idiomatic C++.

And I think it's certainly worth investing more time into.

---

[^which]: Not all of them, just the ones I used in examples: `vector`, `variant`, `string`, `string_view`, `span`, and `unordered_map`. Plus a handful of algorithm and iterator helpers and range adapters.

[^minimal]: If you're curious what those look like on a container, here is a [minimal annotated `vector` sketch](https://compiler-explorer.com/z/bresvWo9a). Don't get too hung up on specific spellings, that's all subject to change on a whim — focus instead on what kind of information is being added/used.

[^incr]: All of the examples in this blog post rely on full checking. That's a good start, but impractical for incremental adoption. So I'm working on the ability to get meaningful lifetime checks even around un-annotated code. Plus, given that I'm just in my own clang fork, I can't exactly open PRs into Boost or {fmt} or Abseil (or libstdc++) to add my annotations into their code, so I'm also working on being able to add lifetime annotations to code I don't own. But that's a topic for a future post.