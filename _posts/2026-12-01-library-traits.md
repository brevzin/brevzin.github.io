---
layout: post
title: "Traits without Language Support"
description: "Using Token Sequence Injection to create more powerful abstractions"
category: c++
tags:
 - c++29
 - ranges
 - reflection
 - injection
pubdraft: yes
---
This post has two origin stories.

Andrei Alexandrescu gave a keynote at ACCU this year entitled [The Next 20 Weeks of Systems Engineering](https://www.youtube.com/watch?v=-RWdevA0gWI), where he talks about the importance of software abstraction in the age of AI-generated code. That got me thinking about being able to create the right tools that let us create better abstractions.

And during the WG21 meeting in Búzios in November, there was an example that kept getting brought up in the context of discussing what to do about Contracts: how Concepts got removed from what eventually became C++11, and were added back into C++20, and that this was a success story that everybody is happy with. Well, except me. I'm not particularly happy about this story, since the Concepts we got in C++20 are a significantly reduced feature from what they originally aspired to be, even after you account for removing definition checking. The Concepts we ended up with *are* simpler — but they accomplish this by way of simply punting all the interesting generic programming problems onto the programmer to deal with themselves.

Last month, I did some [experimentation with `for` loops]({% post_url 2026-11-04-operator-for %}), which showed that it's possible to come up with a pretty nice DSL for internal iteration. That set me up for the next challenge: what kind of DSL can I come up with for concepts?

## A Range Trait

What is a `Range`? There are two functions that we need, `begin` and `end`, that have to return types that have a specific relationship to each other. And we'd like convenient access to those associated types. Today, C++20 ranges provide customization point objects for the operations (`ranges::begin(r)` and `ranges::end(r)`) and alias templates for the associated types (`ranges::iterator_t<R>` and `ranges::sentinel_t<R>`). Of course, when you look at the `range` concept, that tells you nothing about either how to customize its behavior (or whether it's customizable at all, or how) or that these associated types even exist:

```cpp
template<class T>
concept range = requires (T& t) {
    ranges::begin(t);
    ranges::end(t);
};
```

I wanted to do something better. Here, instead, is my version of `Range`:

```cpp
trait!(Range) {
    typename iterator;
    typename sentinel;
    typename value_type = std::iter_value_t<iterator>;

    requires std::input_or_output_iterator<iterator>;
    requires std::sentinel_for<sentinel, iterator>;

    auto begin() -> iterator;
    auto end() -> sentinel;
    auto empty() -> bool {
        return begin() == end();
    }
}
```

Let's get some observations out of the way first. Yes, that is the actual-compiling syntax for this macro. I'll share a link to demonstrate this later. This despite the fact that the stuff between the braces is not valid C++ syntax in and of itself. You can't just write `typename iterator;` for instance (although this was the original C++0x concepts syntax). But that's okay, the point is to be able to provide a nice, convenient, and expressive layer for us to generate the code that we need to generate. The benefit of token macros is that we don't need to change the language to do this, we can just choose language that is suitable for our problem.

> Some people might reasonably object to the title of this post on the grounds that I'm demonstrating all of this using a compiler into which I've personally added a bunch of language features. Fair! But none of those features know anything about traits, which is the interesting part!
{:.prompt-info}

Before getting into what actual code this generates, let's talk about how you would use it. There are three kinds of declarations (~ish?) that you can use in a `trait`:

* associated types (`iterator`, `sentinel`, `value_type`) each give you an alias template: `Range::iterator<R>`, `Range::sentinel<R>`, and `Range::value_type<R>`.
* requirements (`requires`) are just additional constraints that need to be met for a type to satisfy the trait
* associated functions (`begin`, `end`, and `empty`) each give you a customization point object: `Range::begin(r)`, `Range::end(r)`, and `Range::empty(r)`.

In order for a type to satisfy the trait (`Range` itself is a namespace, `Range::models` is a `concept`), it has to be able to resolve all of the associated types, functions, and all the requirements have to be satisfied. And you can use that `concept` the usual way

```cpp
template <class R>
    requires Range::models<R>
auto f(R&& r) -> void;

// or, short-hand
template <Range::models R>
auto f(R&& r) -> void;
```

Roughly speaking, this is the same shape of API that we get from C++20 Ranges. Which is, I think, already pretty cool, since while the *implementation* of the `trait` macro is fairly involved, the declaration above is quite simple and readable and I can get a lot of useful things out of it. And all of the relevant useful things are *right there* in the `trait` definition.

## Using the `trait` Library

My goal here isn't to produce a complete, production-ready trait library. My goal rather is to explore what kinds of abstractions token injection lets us build, and what implementation techniques we can use to build them. And to ultimately validate that token injection is useful. Very, very useful. But before I can show you how it works, I do have to show you how it works.

There are two ways a type can model a trait: structurally (i.e. implicitly) and explicitly.

> Some traits should probably be explicit-only, but I don't have a design for that approach yet, and my goal right now is to experiment with token injection rather than produce a completely production-ready trait system.
{:.prompt-info}

For `Range`, all our favorite containers already model `Range` structurally, and we can see that, and also note that `const` behaves the way you'd want:

```cpp
using V = std::vector<int>;
static_assert(Range::models<V>);
static_assert(Range::models<V const>);

static_assert(std::same_as<Range::iterator<V&>, V::iterator>);
static_assert(std::same_as<Range::iterator<V const&>, V::const_iterator>);
static_assert(std::same_as<Range::value_type<V>, int>);
```

Now, initially, C arrays do _not_ model `Range`, because they don't have `.begin()` and `.end()`. For those types, we can add an `impl` block. Here we're handling `const` and non-`const` arrays in the same block:

```cpp
template <class T, std::size_t N>
struct Range::impl<T[N]> {
    static constexpr auto begin(T (&a)[N])       -> T*       { return a; }
    static constexpr auto begin(T const (&a)[N]) -> T const* { return a; }

    static constexpr auto end(T (&a)[N])       -> T*       { return a + N; }
    static constexpr auto end(T const (&a)[N]) -> T const* { return a + N; }
};
```

Explicit conformance is *exclusive*. If `Range::impl<T>` exists, that's the only place we look, we never consider `T`'s own member functions.

> This also demonstrates how I'm approaching what I'll call "the `const` problem". One of the problems I've always been stuck on a bit is the question of how actually do you handle `const` when it comes to conformance. There are situations where you have some concept `C` that either `T` and `T const` both implement the same way, both implement *differently*, or only `T` implements it. What's the right syntax in the concept declaration to express this, and what's the right syntax in the concept conformance to minimize the tedium for class authors?
>
> In this case, signatures are declared using regular member function syntax, and conformance is checked by adding the `const`-ness of the object with the `const`-ness of the member function. So `Range::models<T>` will look for a `begin` that is callable on a mutable object but `Range::models<T const>` will look for a `begin` that is callable on a const one. There are some nice consequences here, like `Range::iterator<V const>` just does the right thing without needing `const_iterator`, and non-const-iterable views don't need any special casing.
{:.prompt-info}

The other thing to point out in the above is that we didn't explicitly declare an `iterator` type, but we're still able to determine that `Range::iterator<int[10]>` is `int*` and `Range::iterator<int const[10]>` is `int const*`. We actually do that by recognizing that we can deduce our associated type `iterator` from the return type of our associated function `auto begin() -> iterator`.

The deduction here is arbitrarily complicated, too. If we had a Rust-style iterator:

```cpp
trait!(RustIterator) {
    typename Item;
    auto next() -> std::optional<Item>;
}

struct Implicit {
    auto next() -> std::optional<int>;
};
```

Then `Implicit` does satisfy `RustIterator::models` and `RustIterator::Item<Implicit>` is `int`.

Lastly, this library presents with something of a mechanism for definition checking (~ish). It generates a class template `Range::__trait::ref<S>`, which looks like this:

```cpp
namespace Range {
    struct __trait {
        template <class S>
        struct ref {
            S* __p;

            using iterator = /* ... */;
            using sentinel = /* ... */;
            using value_type = /* ... */;

            auto begin() const -> iterator;
            auto end() const -> sentinel;
            auto empty() const -> bool;
        };
    };

    template <class S>
    concept models = /* ... */;

    template <models T>
    using ref = __trait::ref<std::remove_reference_t<T>>;

    template <models S>
    auto as(S& s) -> ref<S>;
}
```

`Range::__trait::ref` — which, as you can see, you can get via `Range::as(r)` — gives you a (non type-erased) type with the minimal signature of `Range`. `r.begin()` and `r.end()` do the right thing for the type — they  might invoke the member functions if `R` implicitly satisfies `Range`, or they might go through the `impl` block if one was explicitly provided. But this'll work for C arrays once we opted them in. So you can use it like this:

```cpp
template <Range::models R>
auto f(R&& _r) -> void {
    auto r = Range::as(_r);

    auto f = r.begin();
    auto l = r.end();
    for (; f != l; ++f) {
        // ...
    }

    size_t s = r.size(); // error, even if R is vector<int>
}
```

This isn't really definition checking, of course. The error still happens at instantiation time. But at least I can't accidentally write a generic algorithm that works for `vector` because it happens to have some operation that my constraint didn't actually require.

> There's a clear problem with this approach: I have to remember to do it. And even if I do remember, `_r` is right there and nothing is stopping me from using it. We can't just shadow names. Wouldn't it be nice if I could just declare that I wanted a `Range` and have that be all I got?
>
> Well, turns out, there's another language feature that I've been working on, [P2481](https://brevzin.github.io/cpp_proposals/2481_forward_ref/p2481r3.html), which lets me do exactly that:
> ```cpp
> template <class R : Range::ref<R>>
> constexpr auto sum(R r) -> typename R::value_type {
>     auto total = typename R::value_type();
>     auto f = r.begin();
>     auto l = r.end();
>     for (; f != l; ++f) {
>         total += *f;
>     }
>     return total;
> }
> ```
> And here `r` is always some `Range::ref`, there is no original `vector` or array or anything else. And this even works for [C arrays](https://compiler-explorer.com/z/EMzcc3Wq4)! What's particularly interesting to me is that P2481 was originally motivating by wanting to implement `std::optional<T>::transform` using explicit object parameters and a better answer for the `std::tuple` converting constructors. I certainly wasn't thinking about how to implement Rust traits at the time, and yet here it is solving a completely different problem.
{:.prompt-info}

I'll get into how all of this works next.

## What Are We Generating?

I've hinted at what all `trait!(Range) { ... }` is actually generating for us: a concept, associated alias templates for our various types, customization point objects, the ability to have structural or explicit conformance, and the actual trait definition has two things that look like overridable defaults. But I think it's about time to talk about what exactly we're generating.

[To the compiler explorer!](https://compiler-explorer.com/z/qx658nez6)

I added a new flag, `-fdump-macro-expansions`, that is trying to be an approximation of Rust's `cargo expand`. It's not as easy, because doing macro expansion in the C++ model I'm developing actually requires compilation in a way that Rust expansion does not, so depending on why your macro is broken, you may not be able to get a dump. But I've found it pretty helpful so far.

In any case, for completeness, here's what the `Range` expansion dumps right now. Although, fair warning, it's not super legible in this form, and some aspects might not even make sense at all before I explain them. But it _is_ just C++ code that we're generating, nothing magical. Also our 14-line definition generates a 170-line collection of utilities, so it's pretty compact.

<details markdown="1">
<summary>Full generated code for <code>Range</code> (170 lines)</summary>

```cpp
namespace Range {
  template <class T> struct impl;
  struct __trait {
    template <class O> static constexpr bool __has_impl = requires {
      sizeof( impl<::traits::base_t<O>>);
    };
    static consteval auto __desc() -> ::traits::detail::desc {
      return { { "iterator" ,"sentinel" ,"value_type" }, { "std::input_or_output_iterator<iterator>" ,"std::sentinel_for<sentinel, iterator>" } };
    }
    template < class iterator , class sentinel , class value_type> struct __spec {
      auto begin() -> iterator ;
      auto end() -> sentinel ;
      auto empty() -> bool ;
    };
    template < class iterator , class sentinel , class value_type> static constexpr bool __requires_0 = std::input_or_output_iterator<iterator>;
    template < class iterator , class sentinel , class value_type> static constexpr bool __requires_1 = std::sentinel_for<sentinel, iterator>;
    template < class iterator , class sentinel> using __assoc_default_value_type = std::iter_value_t<iterator>;
    template < class iterator = ::traits::_assoc<0> , class sentinel = ::traits::_assoc<1> , class value_type = ::traits::_assoc<2> > static consteval auto __deduce_impl_0(::std::type_identity<iterator>) -> ::std::vector<::std::meta::info> {
      return { ^^ iterator , ^^ sentinel , ^^ value_type };
    }
    static consteval auto __deduce_impl_0(...) -> ::std::vector<::std::meta::info> {
      return {};
    }
    template <class Actual> static constexpr auto __deduce_0 = __deduce_impl_0(::std::type_identity<Actual>{});
    template <class O, class... A> requires (__has_impl<O> ? requires(O&& o, A&&... a) {
      impl<::traits::base_t<O>>::begin(static_cast<O&&>(o), static_cast<A&&>(a)...);
    }
    : requires(O&& o, A&&... a) {
      static_cast<O&&>(o).begin(static_cast<A&&>(a)...);
    }
    ) static constexpr auto __custom_begin(O&& o, A&&... a) -> decltype(auto) {
      if constexpr (__has_impl<O>) {
        return impl<::traits::base_t<O>>::begin(static_cast<O&&>(o), static_cast<A&&>(a)...);
      }
      else {
        return static_cast<O&&>(o).begin(static_cast<A&&>(a)...);
      }
    }
    template <class O, class... A> using __result_begin = decltype(__custom_begin(std::declval<O>(), std::declval<A>()...));
    template < class iterator = ::traits::_assoc<0> , class sentinel = ::traits::_assoc<1> , class value_type = ::traits::_assoc<2> > static consteval auto __deduce_impl_1(::std::type_identity<sentinel>) -> ::std::vector<::std::meta::info> {
      return { ^^ iterator , ^^ sentinel , ^^ value_type };
    }
    static consteval auto __deduce_impl_1(...) -> ::std::vector<::std::meta::info> {
      return {};
    }
    template <class Actual> static constexpr auto __deduce_1 = __deduce_impl_1(::std::type_identity<Actual>{});
    template <class O, class... A> requires (__has_impl<O> ? requires(O&& o, A&&... a) {
      impl<::traits::base_t<O>>::end(static_cast<O&&>(o), static_cast<A&&>(a)...);
    }
    : requires(O&& o, A&&... a) {
      static_cast<O&&>(o).end(static_cast<A&&>(a)...);
    }
    ) static constexpr auto __custom_end(O&& o, A&&... a) -> decltype(auto) {
      if constexpr (__has_impl<O>) {
        return impl<::traits::base_t<O>>::end(static_cast<O&&>(o), static_cast<A&&>(a)...);
      }
      else {
        return static_cast<O&&>(o).end(static_cast<A&&>(a)...);
      }
    }
    template <class O, class... A> using __result_end = decltype(__custom_end(std::declval<O>(), std::declval<A>()...));
    template < class iterator = ::traits::_assoc<0> , class sentinel = ::traits::_assoc<1> , class value_type = ::traits::_assoc<2> > static consteval auto __deduce_impl_2(::std::type_identity<bool>) -> ::std::vector<::std::meta::info> {
      return { ^^ iterator , ^^ sentinel , ^^ value_type };
    }
    static consteval auto __deduce_impl_2(...) -> ::std::vector<::std::meta::info> {
      return {};
    }
    template <class Actual> static constexpr auto __deduce_2 = __deduce_impl_2(::std::type_identity<Actual>{});
    template <class O, class... A> requires (__has_impl<O> ? requires(O&& o, A&&... a) {
      impl<::traits::base_t<O>>::empty(static_cast<O&&>(o), static_cast<A&&>(a)...);
    }
    : requires(O&& o, A&&... a) {
      static_cast<O&&>(o).empty(static_cast<A&&>(a)...);
    }
    ) static constexpr auto __custom_empty(O&& o, A&&... a) -> decltype(auto) {
      if constexpr (__has_impl<O>) {
        return impl<::traits::base_t<O>>::empty(static_cast<O&&>(o), static_cast<A&&>(a)...);
      }
      else {
        return static_cast<O&&>(o).empty(static_cast<A&&>(a)...);
      }
    }
    template <class O, class... A> using __result_empty = decltype(__custom_empty(std::declval<O>(), std::declval<A>()...));
    template <class O, class... A> static constexpr auto __dispatch_empty(O&& o, A&&... a) -> decltype(auto) {
      if constexpr (requires {
        __custom_empty(static_cast<O&&>(o), static_cast<A&&>(a)...);
      }
      ) {
        return __custom_empty(static_cast<O&&>(o), static_cast<A&&>(a)...);
      }
      else {
        return ref<std::remove_reference_t<O>>{o}.__default_empty(static_cast<A&&>(a)...);
      }
    }
    template <class S> static constexpr auto __resolved = ::traits::detail::resolve_cached<3>(dealias(^^__trait), ^^S, __desc());
    template <class S> struct ref {
      static_assert(::traits::detail::check_cached(__resolved<S>.error));
      S* __p;
      constexpr ref(S& s) : __p(std::addressof(s)) {} ref(S&&) = delete;
      using iterator = typename [: __resolved<S>.assoc[0] :];
      using sentinel = typename [: __resolved<S>.assoc[1] :];
      using value_type = typename [: __resolved<S>.assoc[2] :];
      constexpr auto begin() const -> iterator {
        return __trait::__custom_begin( static_cast< S &>(*__p));
      }
      constexpr auto end() const -> sentinel {
        return __trait::__custom_end( static_cast< S &>(*__p));
      }
      constexpr auto empty() const -> bool {
        return __trait::__dispatch_empty( static_cast< S &>(*__p));
      }
      constexpr auto __default_empty() const -> bool {
        return begin() == end();
      }
    };
    template <class S> static constexpr bool __satisfied = (__resolved<S>.error == nullptr);
  };
  template < class S> concept has_associated_type_iterator = ( __trait::template __resolved<S>.assoc[0] != ::std::meta::info{});
  template < class S> requires has_associated_type_iterator< S> using __assoc_iterator = typename [: __trait::template __resolved<S>.assoc[0] :];
  template < class S> concept has_associated_type_sentinel = ( __trait::template __resolved<S>.assoc[1] != ::std::meta::info{});
  template < class S> requires has_associated_type_sentinel< S> using __assoc_sentinel = typename [: __trait::template __resolved<S>.assoc[1] :];
  template < class S> concept has_associated_type_value_type = ( __trait::template __resolved<S>.assoc[2] != ::std::meta::info{});
  template < class S> requires has_associated_type_value_type< S> using __assoc_value_type = typename [: __trait::template __resolved<S>.assoc[2] :];
  template < class S , class iterator , class sentinel , class value_type> concept __models_detail = ( std::input_or_output_iterator<iterator>) && ( std::sentinel_for<sentinel, iterator>) && ::std::convertible_to< typename __trait::template __result_begin< S &>, iterator> && ::std::convertible_to< typename __trait::template __result_end< S &>, sentinel> && (!requires {
    typename __trait::template __result_empty< S &>;
  }
  || ::std::convertible_to< typename __trait::template __result_empty< S &>, bool>);
  template < class S> concept __models = (! __trait::template __has_impl<S> || requires( S & self) {
    impl< ::traits::base_t<S> >::begin( static_cast< S &>(self));
  }
  ) && ( __trait::template __has_impl<S> || requires( S & self) {
    self.begin();
  }
  ) && (! __trait::template __has_impl<S> || requires( S & self) {
    impl< ::traits::base_t<S> >::end( static_cast< S &>(self));
  }
  ) && ( __trait::template __has_impl<S> || requires( S & self) {
    self.end();
  }
  ) && has_associated_type_iterator< S> && has_associated_type_sentinel< S> && has_associated_type_value_type< S> && __models_detail< S , __assoc_iterator< S> , __assoc_sentinel< S> , __assoc_value_type< S> >;
  template < class T> concept models = __models< std::remove_reference_t<T> >;
  template < class T> consteval auto check() -> bool {
    return ::traits::detail::check_cached( __trait::template __resolved<std::remove_reference_t<T>>.error);
  }
  template <models T> using ref = typename ::traits::detail::ref_for< __trait::template ref, T>::type;
  template <models T> constexpr auto as(T& t) -> ref< T> {
    return t;
  }
  template < class R> using iterator = typename __trait::template ref<std::remove_reference_t<R>>:: iterator;
  template < class R> using sentinel = typename __trait::template ref<std::remove_reference_t<R>>:: sentinel;
  template < class R> using value_type = typename __trait::template ref<std::remove_reference_t<R>>:: value_type;
  inline constexpr struct {
    template <models R> [[maybe_unused]] constexpr auto operator()( R&& r) const -> iterator< R> {
      return __trait::__custom_begin( static_cast< std::remove_reference_t<R> &>(r));
    }
  }
  begin{};
  inline constexpr struct {
    template <models R> [[maybe_unused]] constexpr auto operator()( R&& r) const -> sentinel< R> {
      return __trait::__custom_end( static_cast< std::remove_reference_t<R> &>(r));
    }
  }
  end{};
  inline constexpr struct {
    template <models R> [[maybe_unused]] constexpr auto operator()( R&& r) const -> bool {
      return __trait::__dispatch_empty( static_cast< std::remove_reference_t<R> &>(r));
    }
  }
  empty{};
}
```
{: .line-numbers }

</details>

Let's go through all of the pieces here in some semblance of order.

### Associated Types

The alias templates are all defined the same way, so we'll start there:

```cpp
namespace Range {
    struct __trait {
        static consteval auto __desc() -> ::traits::detail::desc;

        template <class S>
        static constexpr auto __resolved =
            ::traits::detail::resolve_cached<3>(dealias(^^__trait), ^^S, __desc());

        template <class S> struct ref {
            using iterator   = [: __resolved<S>.assoc[0] :];
            using sentinel   = [: __resolved<S>.assoc[1] :];
            using value_type = [: __resolved<S>.assoc[2] :];

            // ...
        };
    };

    template <class R> using iterator = __trait::ref<std::remove_reference_t<R>>::iterator;
    template <class R> using sentinel = __trait::ref<std::remove_reference_t<R>>::sentinel;
    template <class R> using value_type = __trait::ref<std::remove_reference_t<R>>::value_type;
}
```

This is probably... not super illuminating. Now one of my goals of this whole exercise was just to see if it worked at all. But another was to actually try to compile quickly. What `__resolved` is doing above is doing all the associated type resolution in one go, which everyone else just refers into. `__resolved` is a `traits::detail::cached_resolution<3>` which is basically a `array<info, 3>`. I'll get into how we resolve shortly.

Here, `Range::__trait::ref<S>` is what `Range::as` returns, that was the opt-in approach to sort of, kind of, definition checking that I mentioned. So now we know that

```cpp
Range::iterator<R>
```

is just

```cpp
Range::__trait::ref<remove_reference_t<R>>::iterator
```

is just

```cpp
[: Range::__trait::__resolved<remove_reference_t<R>>.assoc[0] :]
```

Clear? Clear.

Don't worry, I'll walk through the process here. Resolving `Range` for a type `T` involves walking through each of our associated types (we have three) and attempting to resolve all three. If any fail, the whole resolution fails.

1. If `Range::impl<T>` is a complete type, and `Range::impl<T>::iterator` is a type, then that's our association.
2. Otherwise, if we can deduce an associated type from a function, we try to do that. We can deduce `iterator` from `auto begin() -> iterator`, so we pick the correct `begin()` (the one in the `impl` if there is an `impl`, otherwise the one in `T`) and use its return type.
3. Otherwise, if we can't deduce and there is no `impl<T>` and the type is named in `T`, use that. Note that order here matters — `vector<int> const` has a nested type named `iterator`, but that's actually the wrong type! We want `vector<int>::const_iterator`. By preferring deduction from `begin()` to lookup, we get the right answer automatically.
4. Otherwise, if the type has a default value, then we use that.
5. If we've made it this far and have fixed all of our associations, then we run through the additional requirements we have (e.g. in this case, `requires std::input_or_output_iterator<iterator>`)

Checking to see if `Range::impl<T>` is a complete type and, if so, if it has a member named `iterator` is pretty straightforward with reflection, and now I've added a `std::meta::lookup` API to make it even more straightforward. But the other steps here are pretty interesting, so I thought I'd go over them.

### Associated Type Deduction

For every associated function, we generate something of a deduction guide. Our first associated function returns `iterator` (`auto begin() -> iterator`), so its generated block looks like this (formatted a little for readability):

```cpp
template <class iterator = traits::_assoc<0>,
          class sentinel = traits::_assoc<1>,
          class value_type = traits::_assoc<2>>
static consteval auto __deduce_impl_0(std::type_identity<iterator>)
    -> std::vector<std::meta::info>
{
    return {^^iterator , ^^sentinel , ^^value_type, };
}

static consteval auto __deduce_impl_0(...) -> std::vector<std::meta::info> {
    return {};
}

template <class Actual>
static constexpr auto __deduce_0 = __deduce_impl_0(std::type_identity<Actual>{});
```

`traits::_assoc<I>` (along with `traits::_probe<I>`) are just empty classes for distinctness. We use `type_identity<T>` instead of `T` (or `T*`) so that we're just deducing based on the type and don't have to worry about things like conversions, copyability, whether we can form a pointer to a reference, etc.

And then we also have this `spec`:

```cpp
template <class iterator,
          class sentinel,
          class value_type>
struct __spec {
    auto begin() -> iterator;
    auto end() -> sentinel;
    auto empty() -> bool;
};
```

We instantiate `__spec` twice, once with `{ _assoc<0>, _assoc<1>, _assoc<2> }` and once with `{ _probe<0>, _probe<1>, _probe<2> }`. Call the first set `fns_a` and the second `fns_p`. We can then answer two questions without having to do any kind of manual type-walking:

1. We feed `return_type_of(fns_p[k])` into `__deduce_k`. In our example, for `Range`, `k == 0` is `begin`. So `return_type_of(fns_p[0])` is `_probe<0>`. `__deduce_0<_probe<0>>` gives us `{_probe<0>, _assoc<1>, _assoc<2>}`. If any slot `i` is equal to `_probe<i>`, that means it's deducible. In this case, that means `begin()` can deduce `iterator`, `end()` can deduce `sentinel`, but `empty()` cannot deduce anything.

2. We also compare the parameter type lists of `fns_a[k]` and `fns_p[k]`. If these have different parameter types anywhere, that means that we're using an associated type as a parameter, which means we can't deduce it.


This might seem complicated, but it also means that we can deduce `Item` in:

```cpp
trait!(RustIterator) {
    typename Item;
    auto next() -> std::optional<Item>;
}
```

That trait's `__deduce_0` and `__spec` would look like:

```cpp
template <class Item>
struct __spec {
    auto next() -> std::optional<Item>;
};

template <class Item = ::traits::_assoc<0>>
static consteval auto __deduce_impl_0(std::type_identity<std::optional<Item>>)
    -> std::vector<std::meta::info> {
    return {^^Item};
}

static consteval auto __deduce_impl_0(...) -> std::vector<std::meta::info> {
    return {};
}

template <class Actual>
static constexpr auto __deduce_0 = __deduce_impl_0(std::type_identity<Actual>{});
```

And hopefully now it makes sense how this can work without us having to manually implement type deduction or pattern matching or anything of the sort.

Finally, once we recognize that we _can_ deduce an associated type, we finally do deduce it by actually plugging in the return type of the real function into `__deduce_0`. Getting the real functions will be covered [later](#associated-functions).

### Additional Requirements and Defaults

`Range` has two additional requirements, which were spelled:

```cpp
requires std::input_or_output_iterator<iterator>;
requires std::sentinel_for<sentinel, iterator>;
```

And one of our associated types, `value_type`, had a default:

```cpp
typename value_type = std::iter_value_t<iterator>;
```

In order to handle the requirements and defaults, we generate extra stuff in `Range` that looks like this. Note that the requirements are numbered because we don't really know what type we're constraining exactly, but the associated default is named, because we do know that one:

```cpp
namespace Range {
    struct __trait {
        template <class iterator, class sentinel, class value_type>
        static constexpr bool __requires_0 = std::input_or_output_iterator<iterator>;

        template <class iterator, class sentinel, class value_type>
        static constexpr bool __requires_1 = std::sentinel_for<sentinel, iterator>;

        template <class iterator, class sentinel>
        using __assoc_default_value_type = std::iter_value_t<iterator>;
    };
};
```

Once we resolved all the other types, if `value_type` is still unresolved and has a default, then we can see if `__assoc_default_value_type` works when we give it all of the other associated types by name. If it does, that's our default, otherwise we're not a `Range`. It's pretty cool that just pasting the names... works.

And then once we have all of our associated types, we check each of our `__requires_k` for each requirement, based on all of those associated types. Again we're just pasting the code the user gave us, and the name resolution will do the right thing.

### Associated Functions

The most boilerplate of all the boilerplate that we're generating is how we handle the associated functions. For every associated function (`Range` has 3, `RustIterator` has 1), we generate this:

```cpp
namespace Range {
    template <class T> struct impl;
    struct __trait {
        template <class O, class... A>
            requires (__has_impl<O>
                      ? requires(O&& o, A&&... a) { impl<::traits::base_t<O>>::begin(static_cast<O&&>(o), static_cast<A&&>(a)...); }
                      : requires(O&& o, A&&... a) { static_cast<O&&>(o).begin(static_cast<A&&>(a)...); })
        static constexpr auto __custom_begin(O&& o, A&&... a) -> decltype(auto) {
            if constexpr (__has_impl<O>) {
                return impl<::traits::base_t<O>>::begin(static_cast<O&&>(o), static_cast<A&&>(a)...);
            } else {
                return static_cast<O&&>(o).begin(static_cast<A&&>(a)...);
            }
        }

        template <class O, class... A>
        using __result_begin = decltype(__custom_begin(std::declval<O>(), std::declval<A>()...));
    };

    inline constexpr struct {
        template <models R>
        constexpr auto operator()( R&& r) const -> iterator<R> {
            return __trait::__custom_begin(static_cast<std::remove_reference_t<R>&>(r));
        }
    } begin{};
}
```

This is a lot of typing, but is actually pretty normal C++ metaprogramming:

* `__custom_begin(r)` will do `impl<R>::begin` if `impl<R>` is a complete type, otherwise do `r.begin()`
* `__result_begin<R&>` is the result of `__custom_begin(r)` (we need this for type deduction, as described earlier)
* `Range::begin` is our customization point object that calls `__custom_begin(r)`, constrained on `Range::models<R>`

Now, remember our trait looked like this:

```cpp
trait!(Range) {
    typename iterator;
    typename sentinel;
    typename value_type = std::iter_value_t<iterator>;

    requires std::input_or_output_iterator<iterator>;
    requires std::sentinel_for<sentinel, iterator>;

    auto begin() -> iterator;
    auto end() -> sentinel;
    auto empty() -> bool {
        return begin() == end();
    }
}
```

The blob for `empty` looks the same as the blob for `begin` (we have a similar `__custom_empty` and `__result_empty`), but then we also have one more function: `__dispatch_empty`:

```cpp
namespace Range {
    template <class T> struct impl;
    struct __trait {
        template <class O, class... A>
        static constexpr auto __dispatch_empty(O&& o, A&&... a) -> decltype(auto) {
            if constexpr (requires { __custom_empty(static_cast<O&&>(o), static_cast<A&&>(a)...); }) {
                return __custom_empty(static_cast<O&&>(o), static_cast<A&&>(a)...);
            } else {
                return ref<std::remove_reference_t<O>>{&o}.__default_empty(static_cast<A&&>(a)...);
            }
        }
    };
}
```

We call into `ref` here, unlike anywhere else, because that's where we can paste the default definition of `empty()` in a form that makes sense. Filling out the definition of `ref` now that we've seen all the pieces:

```cpp
namespace Range {
    struct __trait {
        template <class S>
        struct ref {
            S* __p;

            using iterator   = [: __resolved<S>.assoc[0] :];
            using sentinel   = [: __resolved<S>.assoc[1] :];
            using value_type = [: __resolved<S>.assoc[2] :];

            auto begin() const -> iterator {
                return __trait::__custom_begin(*__p);
            }

            auto end() const -> sentinel {
                return __trait::__custom_end(*__p);
            }

            auto empty() const -> bool {
                return __trait::__dispatch_empty(*__p);
            }

            auto __default_empty() const -> bool {
                return begin() == end();
            }
        };
    };
}
```

Here, `ref<S>::begin` and `end` call `__custom_begin` and `__custom_end`, but `ref<S>::empty` calls `__dispatch_empty`. Where `__dispatch_empty` will call back into `__default_empty` to get the default behavior. And there's our default `begin() == end()` expression, which works even for C arrays, because now `this` is always some `ref<S>` which definitely has `begin()` and `end()`! We didn't even attempt to parse the default implementation of `empty()` provided in the trait, we just pasted it into the body of `__default_empty()`.

### Coercing Return Types

The last example I want to show is the kind of evil types that standard library implementers have to deliberately work around.

We want to have a predicate trait (and yeah, this library supports parametrization, because why not?)

```cpp
trait!(Predicate<class Arg>) {
    auto operator()(Arg) const -> bool;
}
```

Now let's try to use it using our definition-checked wrappers:

```cpp
template <Predicate::models<int> P, Predicate::models<int> Q>
constexpr auto count_both(std::vector<int> const& v, P p_, Q q_) -> int {
    auto p = Predicate::as<int>(p_);
    auto q = Predicate::as<int>(q_);
    int n = 0;
    for (int i : v) {
        if (p(i) and q(i)) { // Does this work??
            ++n;
        }
    }
    return n;
}
```

> Note here it's `Predicate::models<int>` and not `Predicate<int>::models` because if I made `Predicate` a class template so that `Predicate<int>` worked, `models` would have to be a member `concept` and we don't have such a thing. So instead `Predicate` is a namespace and all the template parameters move inward. Meh.
>
> Also note here, with [P2481](https://brevzin.github.io/cpp_proposals/2481_forward_ref/p2481r3.html), we could instead spell the parameters as:
> ```cpp
> template <class P : Predicate::ref<int, P>, class Q : Predicate::ref<int, Q>>
> constexpr auto count_both(std::vector<int> const& v, P p, Q q) -> int;
> ```
{:.prompt-info}

It's a silly example, but look at that scary looking `and` in there. We're just checking that the call operator converts to `bool`, what if it does that but also is:

```cpp
struct Evil {
    bool b;
    constexpr operator bool() const { return b; }
    friend constexpr auto operator&&(Evil, bool) -> Evil { return {false}; }
};

constexpr auto is_even = [](int i) { return Evil{i % 2 == 0}; };
constexpr auto is_small = [](int i) { return i < 10; };

static_assert(is_even(4));
static_assert(is_small(4));
static_assert(not (is_even(4) and is_small(4))); // wat
```

But does `count_both` work? [Yes, it works](https://compiler-explorer.com/z/vfc63s47v):

```cpp
static_assert(count_both({1, 2, 4, 11, 12}, is_even, is_small) == 2); // ok
```

Because everything through `Predicate` actually gives you `bool`:

```cpp
static_assert(Predicate::call<int>(is_even, 4));
static_assert(std::same_as<decltype(Predicate::call<int>(is_even, 4)), bool>);
```

That's already pretty neat. But I can do one better. For traits that don't have any associated types, I'm also generating a non-owning, type-erased reference named `dyn` (think `function_ref`). So this formulation, where `count_both` is a regular function, [also works](https://compiler-explorer.com/z/3Gj5zE3WK):

```cpp
using Pred = Predicate::dyn<int>;

constexpr auto count_both(std::vector<int> const& v, Pred p, Pred q) -> int {
    int n = 0;
    for (int i : v) {
        if (p(i) and q(i)) { // Does this work??
            ++n;
        }
    }
    return n;
}
```

Note that `count_both` is no longer a function template, yet it's still `constexpr`. And just to remind you, this was all we wrote to declare `Predicate`:

```cpp
trait!(Predicate<class Arg>) {
    auto operator()(Arg) const -> bool;
}
```

### Show Me The Code Already!

I've gotten this far in a blog purportedly about code injection without actually showing any code injection. Or rather, I showed the usage side of the `trait!` macro, but not how to implement it. How do we parse this not-actually-but-almost-C++ in C++? That part is interesting, sure, but it's mostly about iterating on the token injection API and making sure it's clean and fast. That's where I'm spending a lot of time now. And, indeed, during the few weeks I spent working on this blog post, I pretty significantly iterated on both the design of `trait!` and the backing library API.

> One of the changes I made was allowing you to write `trait!(Range){ ... }` instead of `trait!(Range, {...})`, since I think it reads nicer. That's not just for this library, it's also a pretty nice improvement to the `for_each!` macro I'd previously shown, which can now look [like this](https://compiler-explorer.com/z/o6Yv6e54W):
> ```cpp
>  for_each!(int i : make_rng()) {
>     std::cout << "* got " << i << '\n';
>     if (i > 10) {
>         break;
>     }
>  }
> ```
{:.prompt-info}

You can see the implementation [here](https://github.com/brevzin/llvm-project/blob/compiler-explorer/barry/examples/traits/traits.hpp). Probably the _most_ interesting part is answering the question of how exactly we parse the trait body. The main workhorse there is `traits::detail::parse`, which converts the contents into a `vector<item>`, where `item` is going to be either an associated type, a requirement, or function.

As we iterate, we look at the first token. If it's `typename`, then we have an associated type — either of the form `typename identifier;` or `typename identifier = something;` If it's `requires`, then we have a requirement of the form `requires something;` Those cases are pretty straightforward to parse.

The hard case is parsing a function declaration — which rather than do by hand, we actually defer to a library API:

```cpp
auto [decl, rest] = std::meta::parse_declaration(ts, {.enclosing_template = scope});
```
where `scope`, for the `Range` case, will be the token sequence `^^{ class iterator, class sentinel, class value_type }`. That allows the compiler, which already knows how to parse function declarations, to just parse it for us without having to write it by hand. It's likely other such APIs will need to be added to cover other parsing use cases. The result is a pair, with `decl` being a `std::meta::info` representing the function declaration (which we can then query to find useful things like its name, return type, and parameters) and `rest` being the remaining `token_sequence`.

Once we finally do parse, let's look at a snippet of actual injection. Earlier I talked about just being able to paste snippets of code from the user. One such case was generating the default implementation of `empty()`. What does that actually look like? This is where `__default_empty` comes from (`body` here includes the `{}`s):

```cpp
if (not it.body.empty()) {
    ref_defaults += ^^{
        constexpr auto ${ std::meta::id("__default_", it.logical) }($params) const
            -> $ret ${ it.body }
    };
}
```

That's it. I didn't have to figure out what `begin()` in the body meant, how to make it call the correct customization point, or even have to know that there was a call to `begin()` in the first place. I just had to get the tokens to the right place.

## Where Are We Now

Let's get back to my `Range` trait. It's 14 lines of code (if you include the newlines and `}`s):

```cpp
trait!(Range) {
    typename iterator;
    typename sentinel;
    typename value_type = std::iter_value_t<iterator>;

    requires std::input_or_output_iterator<iterator>;
    requires std::sentinel_for<sentinel, iterator>;

    auto begin() -> iterator;
    auto end() -> sentinel;
    auto empty() -> bool {
        return begin() == end();
    }
}
```
{: .line-numbers }

For those fourteen lines, we got: a concept, three associated type aliases, three customization point objects, the ability to have either structural conformance or exclusive explicit conformance, overridable defaults, return-type coercion, and a minimal-interface proxy. All in one place where a reader can actually see the whole picture at a glance.

Now, is it as nice as Rust Traits or Swift Protocols? No. Hardly.

But that's kind of the point, and it continues the point that I made in [the `operator for` post]({% post_url 2026-11-04-operator-for %}). C++20 Concepts gave us a minimal version and punted associated types, customization points, and conformance onto library authors to reinvent poorly by hand. With token injection, we don't have to wait for somebody to invest the time and effort to propose a new trait feature for C++ and try to ship it in a working compiler. We can experiment and build our own abstractions ourselves.

That brings me back to Andrei's keynote. If the future really is more code written faster, then the abstractions we are able to produce matter more than ever. A 14-line `trait!` declaration becomes the source of truth for all these disparate utilities, which makes it easier for generic code to be more consistent. And that's _just_ traits, a fairly small library (it's only about 900 lines of code). Imagine the same pattern applied to other problems in other domains.

Now... I've barely even shown how `trait!` itself is implemented. But the real question was always whether token sequence injection is actually worth the complexity: whether it lets us build genuinely _better syntax_ suited to the problem.

I would say, so far, the answer is pretty clearly yes.