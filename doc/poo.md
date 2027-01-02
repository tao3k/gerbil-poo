# Prototype Object Orientation in Gerbil Scheme

This directory implements POO, a system for Prototype Object Orientation,
with a pure lazy functional interface, as well as multiple-inheritance.

## Conceptual Overview of POO

### Prototypes: the Essence of Object Orientation

In POO, an *object*, embodies two related but very different concepts,
that it is important to distinguish: a *prototype*, and an *instance*.

*Prototypes* are open recursion schemes used to represent the partial,
incremental specification of computations.
You can *compose* prototypes together to piece those
partial specifications into more complete specifications,
according to a process called *inheritance*.

Once you have reached a specification to your liking
by composing smaller prototypes into bigger prototypes,
you can extract the according computation and compute its result
by *instantiating* the prototype of your choice,
using a simple *fixed-point* operator, yielding an *instance*.

In a prototype object language, these prototypes,
their composition and their instantiation, are activities that take place
*at runtime*, amidst arbitrary computations, and not just *at compile-time*
with onerous restrictions as is the case in most “OO” languages (see below).

### Instances

_Typically_, an *instance* is shaped as a set of *slots*,
each binding a *name* to a *value*.

(Note: in other languages, *slots* may instead be called
“fields” or “attributes”;
or, when the associated values are functions, the slots, or their values, are
often called “methods” or “members” (or “member functions”) of the instance.)

A *prototype* is an incremental description of how each slot of an instance
can be computed from (a) the other slots of the instance,
and (b) slot computations *inherited* from some super-prototypes.
The inherited slot computations can recursively refer to
further inherited slot computations; while more slots may refer to each other.
When *instantiating* a prototype into an instance,
the resulting instance is the fixed point of all these computations.

The slot names are usually strings,
symbols (interned strings) in symbolic languages, or sometimes
identifiers (compile-time entities, often elided at runtime for performance).
The values are arbitrary, but there may be formal or informal constraints
for the values associated to a given slot
to be restricted to a type associated to the slot.

Thus, in this common case, the *instances* are some kind of “records” or
“dictionaries”—indeed often class or typeclass descriptors (see below).

However, in the most general case, the instances of a prototype need not be
“records”, “products”, “dictionaries”, or “class descriptors”,
but can be values of arbitrary types:
numbers, functions, pictures, music, processes, documents, configuration files,
etc.

Still, having all (or at least common) instances be of some dedicated kind,
enables a very nice feature in prototype object languages:
conflating instance and prototype in a single entity, the “object”.
Obviously this is not possible when the instance values are
primitive values (e.g. numbers, characters, strings)
of the underlying system on top of which the object system is built:
these primitive values have no space to preserve a memory of
the computation that led to them.
(Although, e.g. in Clojure, many “primitive” values that are not themselves
primitive values of the underlying Java or JavaScript implementation
possess a `meta` field that can be used to store such information.)

### Conflating Instance and Prototype

In a pure functional setting, where there can be no side-effect,
all instances of a prototype are necessarily equal:
all slot computations will necessarily will yield the same results,
no matter how many times they are attempted.

Thus, you can cache the instance with the prototype — or, seen another way,
you can carry with every instance the prototype from which it was generated
(and it wasn’t explicitly computed by instantiating a prototype, that’s
equivalent to having been instantiated by a prototype that yields a constant).
Thus, it is meaningful in a pure functional setting (or mostly pure one)
to manipulate together prototype and instance as a single entity, the *object*;
and it is both meaningful and practical to do so in a way that
the two can be separated whenever needed:

  - You can use the object’s prototype to further build new prototypes,
    and the associated instances and objects, at which point you ignore
    or discard the instance information from the object.

  - You can shallowly copy the object’s instance or use and export its
    computation results, at which point you ignore or discard the prototype
    information from the object.

  - Or, what is very interesting, you can manipulate the object without
    having to know or decide in advance when the information is complete
    or when it isn’t, for even “complete” they can be further composed,
    refined, overridden, inherited from, extended, restricted, decomposed,
    etc., to build further objects, themselves extensible and manipulatable.

  - This ability to copy the parts of a computation you like, disassemble
    and reassemble them differently, removing some parts and adding new ones,
    etc., make prototype object programming extremely useful for rapid
    configuration changes to interactively react to new ideas and circumstances.

### Inheritance

When you compose prototypes together, the information specified in
earlier/leftmost/child/sub- prototypes takes *precedence* over
the information from the latter/rightmost/parent/super- prototypes.
We also say that the former prototypes *override* the latter,
and that the values the former compute may *inherit*
from the values the latter compute, or *delegate* to them.
(Beware: in Nix, some of the traditional “extension” functions,
which are otherwise essentially equivalent to the above,
reverse left and right in this precedence order).

When combining prototypes together, we call *inheritance* the structure
resulting from their child/parent sub/super relationships.

#### Single Inheritance

The simplest way to combine prototypes is by “single inheritance”:
each prototype may inherit from one direct super prototype, that
may inherit from one direct super prototype, etc.
The inheritance relationship between prototypes is thus a total order.
The inheritance data structure is a list.
To instantiate, you compose all the prototypes in the list,
and take the fixed-point.

Single inheritance is simple to implement, has a few easy optimizations,
and is often used at first in object systems.
The first version of POO used single-inheritance, as do Jsonnet
and the Nix “extension systems” that inspired its design.
But single inheritance has drawbacks: while you can keep “mixin” prototypes
that you may carefully insert in your inheritance hierarchies,
you cannot automatically combine a mixin with those it depends on,
or, when many mixins depend on super-mixin, multiple copies of that super-mixin
will be inserted in your prototype list, sometimes out-of-order, in a way
that one mixin duplicates or overrides the behavior of the other.
Soon, you end up manually curating complex dependencies between mixins,
and this management doesn’t scale when you start to use libraries.

#### Multiple Inheritance

A more elaborate solution is multiple inheritance, wherein
a prototype may declare several other prototypes
as direct “super” prototypes that it depends on.
The inheritance relationship is a partial order;
the inheritance structure is a directed acyclic graph (a DAG).
Users may thus express the fine dependencies between their mixins
without causing some mixins to be inserted multiple times and/or out of order.

Still, to compose your prototypes, you need a list, a total order,
such that you can chain your partial computations from left to right.
Therefore, to instantiate a prototype, you must first *linearize*
its inheritance DAG into a *precedence list*,
a total order that completes the DAG, of which the DAG is subset.
There are many ways to linearize it. Gerbil V19 uses C4, an extension of
[C3 linearization](https://en.wikipedia.org/wiki/C3_linearization),
for POO's prototype DAGs. The important object-model property is that the
precedence list
of a super-prototype is always a sub-list (not necessarily contiguously)
of the precedence list of its sub-prototypes.
This changes how prototypes are ordered, not what defines behavior: objects
still compose prototypes, and their slots supply and override computations.

### Prototypes Easily Generalize Classes

In “class-based” languages, there are two separate stages of computation,
each of them limited in expressiveness. In the earlier stage, at compile-time,
the instances are classes or class-descriptors, and very few computations are
available beside direct inheritance of class prototypes.
The distinction between class-as-prototype (partial information about a type)
and class-as-instance (a data type) is seldom made explicit,
or the relationship well understood and explained.
In the latter stage,
no composition or instantiation of prototypes is allowed anymore, and
though some runtime entities may be called “objects” or “instances”,
they are only the elements of the types, with no fixed point involved.

It is trivial to implement classes on top of prototypes:
just design a simple representation for type descriptors as your instances,
and the prototypes for the type descriptors will naturally be classes.

It is practically infeasible to implement prototypes on top of classes:
as the best approximation you can create “singleton classes”, but
can only build them at compile-time;
all the runtime manipulations you might want to do are impossible
with the builtin compile-time-only class mechanism.
Meanwhile, typical type restrictions associated to classes
will force you to use extremely onerous encodings for
dynamic-typing-on-top-of-static-typing,
to be able to express the arbitrary computations
you may want to do with prototypes, at which point they are too cumbersome to
interoperate with the rest of your program, in addition to being
an order of magnitude too verbose for their own good.

### The Essence of OOP

Prototypes embody the essence of both
functional and object-oriented programming.
On top of this solid conceptual foundation,
we can easily build traditional object system features,
such as classes, multiple-inheritance, default slot values, etc.

## Historical Background

The semantics of POO is very close the object systems of the
[Nix Expression Language](https://nixos.wiki/wiki/Nix_Expression_Language)
(as defined as a library in a few lines in
[`nixpkgs/lib/fixed-points.nix`](https://github.com/NixOS/nixpkgs/blob/master/lib/fixed-points.nix)),
itself essentially identical to the builtin object system built of
[Jsonnet](https://jsonnet.org/).
Other influences of note include the
[Slate language](https://github.com/briantrice/slate-language)
and of course the Yale T Scheme object system by Jonathan Rees.
(But we weren’t much inspired by the prototype object system of JavaScript.)

Moreover, we also added
multiple inheritance and default arguments in the style of CLOS,
and originally C3 linearization in the style of Dylan, just like we also did for Nix in
[POP](https://github.com/divnix/POP)
(see the explanation in [POP.md](https://github.com/divnix/POP/blob/main/POP.md)).

Pure lazy functional prototype object systems are ideal to
incrementally define such things as:
  - configuration for building, installing, and deploying software
    on a machine or network of machines
    (as used by Nix, NixOS, DisNix, NixOps,
    but also by Nix or Jsonnet front-ends to terraform or kubernetes);
  - compile-time representation of objects, types and classes inside a compiler;
  - objects with dynamic combinations of traits
    that are hard to express in class-based systems;
  - rich user interfaces with interactively defined configurations.

Each prototype specifies a list of super-prototypes to directly inherit from.
These direct super-prototypes may themselves depend on other prototypes.
The direct and indirect super-prototypes are organized in
a DAG (a Directed Acyclic Graph).
This inheritance graph is reduced to a *precedence list*
using a *linearization algorithm* that yields a total order
compatible with the partial order of the DAG.
On Gerbil V19, POO uses the runtime's C4 linearization for its prototype DAGs.
The precedence contract is:
the precedence list of a prototype always includes
as (possibly non-contiguous) sublists the precedence lists
of each of its superclasses, and its direct superclasses are included
as early as possible in the list.

A list of prototypes can be combined into a new prototype by *inheritance*.
_Within the scope of this combination_,
each prototype in the list is considered a *super-prototype* of
the prototypes appearing earlier in the list,
and a *direct super-prototype* of the prototype
appearing before indirect super-prototypes immediately before it.
The earlier prototype is said to *inherit from* the super-prototypes,
and to *directly inherit from* its direct super-prototype.
To compute a slot in the combination,
the formula specified by the prototype at the head of the list is used;
if that formula invokes the inherited slot computation, then
the formula for its direct super-prototype is used,
which may in turn invoke the formula from its further direct super-prototype,
etc.

If a prototype doesn’t specify a slot definition,
the result is functionally equivalent to
specifying a slot definition that explicitly just invokes and reuses
the inherited slot computation.
If the last prototype in an inheritance list
implicitly or explicitly invokes its inherited slot computation,
then the combined prototype will in turn invoke
its direct super-prototype when further combined.
If the prototype is instantiated without further combination, then
an error is raised when a slot is computed
that invokes an inherited computation past
the end of the inheritance list.

Note that in the current model, the only way the super-prototype is used is
by invoking the inherited computation of a slot
within the computation of that very same slot:
they are not currently allowed to access a reified “super-instance”
with a notional mapping of slot names to values, or
to access other slots than the current one in that notional mapping.
This allows for notable simplifications in the implementation,
compared to indeed allowing access to such a reified “super-instance”,
or to layers of slot bindings, one for each prototype involved in an instance.

In a pure functional lazy setting, all instances of a prototype are the same;
it is appropriate to speak of *the* instance of that prototype, and
to manipulate them together into a single *object*:
when used as part of combinations, the prototype part is used;
when accessing slots, the prototype is implicitly instantiated
and the associated instance is used.
A single special form `.o` is used to define an object
that simultaneously embodies a prototype and its instance.

If you use side-effects, it is good discipline
(to be enforced in a future version of POO?)
that any prototype used as super-prototype should be immutable
by the time any such combination is instantiated.
To instantiate a prototype `object` multiple times
for the purpose of side-effects,
“just” create a new instance with `(.mix object)`.

### Further common concepts

A slot computation that doesn’t invoke its inherited computation
is said to *override* it.
The simplest slot definition is to specify a constant value as the computation,
which will indeed override any inherited computation.

It is not uncommon for a slot computation to always raise an error,
or to be left undefined,
which will also implicitly result in an error if accessed:
a further prototype may override this definition, and
the error will only be raised if that default computation is invoked
rather than overridden.

A more advanced slot computation may invoke the inherited value and modify it,
for instance increment a count, add one or many elements to a list or set, etc.
The case is common enough that there is a special syntax for
when a slot computation always invokes its inherited computation
and modifies its result.

A *method* is a slot the value of which is a function.
The body of the function may or may not use the values of other slots.
The special form `.call` can be used to directly invoke a method.

A *mixin*, or *trait*, is a prototype specifying
a partial increment of computation,
referring to slots that it doesn’t define, and/or
providing slots that are meant for further use rather than as final values.
Unlike perhaps in other object systems, in POO there is no
technical difference, syntactic distinction, or special semantic treatment,
between prototypes that are or aren’t mixins.

Slot computations aren’t evaluated until an prototype is instantiated and
the corresponding slot is accessed using the `.ref` function
(or derivative special forms `.call` and `.get`).
Slot computations are thus *lazy*, and may in turn trigger
the lazy computation of further slots.
Internally, the implementation uses
the standard module `std/lazy` where appropriate.

When incrementally describing a configuration, often
a hierarchy of prototypes is defined.
That’s where the dual nature of objects as both prototypes and instances
becomes really handy:
an object slot may itself contain an object, and so on,
and you don’t need to track which is which to recursively instantiate them
— every recursive object will be automatically and lazily instantiated
right at the place it is expected when you print or otherwise use
the final configuration object.
Internal objects typically contain references back to
the surrounding containing object,
from which they can access configuration
for parent and sibling configuration objects;
for instance a server’s IP address and configuration port
will be propagated for use by clients,
that may in turn offer services for use by further clients.
When a mixin adding a service may incrementally refine
recursive configuration objects for many clients and servers...
Beautiful incremental configuration.

### POO Definition Syntax

You can define a *poo* with the special form `.o`
(where the dot is a marker for special POO syntax,
where the “o” stands for “object”,
and where the syntax is deliberately kept short),
or the special brace syntax (see below), with the following template:

```
(.o [([:: [self [super [extra-slots ...]]]])] slot-definitions ...)
```

The first list of parameters is optional;
it can be omitted, or it can specified as an empty list `()`
to prevent confusion in case you define a macro the users of which
might want to use the keyword `::` as the name of a slot.
In that list:

  * The optional parameter `self` specifies a symbol that will be bound to
    the *instance* whose values are computed. Note that this instance
    need not be that of the *prototype* being currently defined, but may be
    that of any prototype that inherits from the prototype being defined.

  * The optional parameter `super` specifies a prototype, list of prototypes,
    or recursively nested lists or pairs of prototypes,
    that the prototype being currently defined *directly* inherits from.
    You can specify the empty list `[]` if there are no such super-prototypes.

  * The optional following list of parameters are as many of slot names that
    will be bound to macros to access the relevant slots of the instance being
    computed when the particular slot value is computed.
    Definitions for these slots are presumably to be provided by
    other prototypes in the object being instantiated,
    since those in the current prototype will already be implicitly included
    in the list of symbols to bind.

    ```scheme
    (def o {(:: @ [] y)
      x: y})
    (def (make-o-with val) {(:: @ [o]) y: val})
    (def i (make-o-with 1))
    (check-equal? (.@ i x) 1)
    (check-equal? (.@ i y) 1)
    ```

    In the above example, `y` is a lazy access to another slot named `y`.
    If you try to compute `(.@ o x)` it will fail
    saying that the slot is unbound.
    If you compose `o` with another prototype
    that defines `y` and doesn’t override `x`,
    then `x` will be bound to the same value as `y`.

Each entry in `slot-definitions` specifies how to compute a given named slot:

  1. When the computation `form` wholly ignores the inherited computation,
     and *overrides* it, the entry is simply:
     ```scheme
     (slot-name form)
     ```

  2. When the computation always invokes the inherited computation and
     passes it to a combining function `function-form`,
     to be optionally followed by extra arguments `extra-function-args`
     in the function call, the entry is:
     ```scheme
     (slot-name => function-form extra-function-args ...)
     ```

  3. As a special case of the above, when the function is `.+` which
     overrides the first prototype argument with the second one
     (by appending the first to the supers of the second). The entry is:
     ```scheme
     (slot-name =>.+ overriding-prototype)
     ```

     A simple example, where we override the original prototype argument `{y: 1}`,
     to `{y: 2}`.
     ```scheme
     (def p {x: {y: 1 z: 5}})
     (def o {(:: @ p) x: =>.+ {y: 2} })
     (assert-equal! (.@ (.@ o x) y) 2)
     (assert-equal! (.@ (.@ o x) z) 5)
     ```

  4. In the more general case that the computation may or may not invoke the inherited computation,
     depending on some condition, then a user-specified symbol will be bound to
     a special form invoking that inherited computation, and the computation `form`
     may use that special form; then the entry is:
     ```scheme
     (slot-name (inherited-computation) form)
     ```

     A simple example, where we have a computation `f` which evaluates to 1,
     a special form `use-f` which expands to use computation `f`.
     ```scheme
     (def (f) 1)
     (defrules use-f () (use-f (f)))
     (def o {x: f use-f})
     (assert-equal! ((.@ o x)) 1)
     ```

  5. As a short-hand for a common case, a slot may be defined to take the value
     of a same-named variable in the surrounding lexical scope. The entry is simply:
     ```scheme
     (slot-name)
     ```
     or even just
     ```scheme
     slot-name
     ```
     To capture an explicit expression, write `(slot-name := expression)`.
     It is evaluated once during construction in the surrounding lexical scope.
     The resulting value is available to descendants through ordinary inheritance.

  6. You can also define a default value for a slot.
     This value cannot depend on either `self` or `super` arguments;
     instead it serves as base for the recursion, the ultimate `super` argument,
     that will override inherited defaults or be overriden by further defaults.
     The default is computed as the most-overriding of all of them, and *then*
     the usual methods are called. The entry for that is as follows:
     ```scheme
     (slot-name ? default-value)
     ```

  7. As an alternative to a simple `(slot-name form)`, `(slot-name => form)`
     `(slot-name =>.+ form)`, or `(slot-name ? default-value)`,
     you can write as a keyword `slot-name:` followed by the `spec`
     with the optional `=>` or `=>.+` before it.
     ```scheme
     slot-name: form
     slot-name: => form
     slot-name: =>.+ form
     slot-name: ? default-value
     ```

As a short-hand, a new variable may be defined and bound to a prototype object
with the form:
```scheme
(.def (name [self] [super] [slots ...]) slot-definitions ...)
```
That form is equivalent to
`(def name (.o (:: name super slots ...) slot-definitions ...))`.
The `name` can be a simple symbol in which case the options are omitted.

The special brace syntax is available if you `(import :clan/poo/brace)`
and overrides the `{}` syntax of Gerbil
so that `{spec ...}` is the same as `(.o spec ...)`.
Note that this works by overriding the binding of the special symbol `@method`,
and that to define or use Gerbil methods,
you will have to use `(@@method x ...)`
where you previously would have used `{x ...}` or `(@method x ...)`.

### POO Usage Syntax

To combine any number of objects or recursive list of objects using inheritance,
use the function `.mix`:
```scheme
(.mix object1 [object2 [object3 object4] object5] object6 [] object7)
```

To refer to a slot in an object, use the function `.ref`:
```scheme
(.ref object 'x)
```

To access a slot named by a constant symbol, use the macro `.get` as short-hand:
```scheme
(.get object x)
```
The macro also works with any constant object for a name;
if multiple names are specified, the names are used in sequence
to recursively access slots of nested objects:
```scheme
(.get object x y z)
```

You can recognize whether a value is a POO object with `object?`
```scheme
(assert-equal! (object? (.o (x 1) (y 2))) #t)
(assert-equal! (object? 42) #f)
```

(The predicate for Gerbil’s builtin object type is reexported as `@object?`
and its constructor as `@make-object`.)

A few special forms allow for side-effects.
They break the usual pure functional interface, so use with caution.

1. The `.put!` special form side-effects the value of a slot
   in an object’s *instance*, without modifying its *prototype*.
   You can even create slots that have no definition in the prototype:
   ```scheme
   (.def o a: 1)
   (assert-equal! (.@ o a) 1)
   (.put! o 'a 2)
   (.put! o 'b 3)
   (assert-equal! (.@ o a) 2)
   (assert-equal! (.@ o b) 3)
   (def o2 (.mix o))
   (assert-equal! (.@ o2 a) 1)
   ```

2. The `.set!` is like `put!` with a constant, implicitly quoted, slot name:
   ```scheme
   (.def o a: 1)
   (assert-equal! (.@ o a) 1)
   (.set! o a 2)
   (assert-equal! (.@ o a) 2)
   ```

3. The `.putslot!` special form will modify
   a method definition in the prototype.
   Note that if the object or other objects inheriting from it
   have already been instantiated,
   this change will not affect these existing instances, and that
   you may have to explicitly call `uninstantiate-object!` on them
   to flush their instances
   — which will also forget any modification from `put!`.
   Also note that in the current implementation,
   the cost of this function is linear in the number of slots
   directly defined in the prototype
   (as opposed to defined in one of the prototype’s supers).
   The arguments are `.putslot!` are the object,
   the slot name, and a spec, which can be one of:
   - `($constant-slot-spec value)` for a constant value;
   - `($thunk-slot-spec thunk)` for a zero-argument function that
     computes the value;
   - `($self-slot-spec fun)` for a one-argument function that
     computes the value from the instance `self`;
   - `($computed-slot-spec fun)` for a two-argument function that
     computes the value from the instance `self` and
     a function `superfun` that computes the inherited slot value.

   ```scheme
   (.def o a: 1)
   (.def (p @ o) b: 2)
   (.putslot! o 'c ($constant-slot-spec 3))
   (.putslot! o 'd ($thunk-slot-spec (lambda () (+ 3 4))))
   (.putslot! o 'e ($self-slot-spec (lambda (self)
       (map (lambda (slot) (.ref self slot)) '(a b c d)))))
   (.putslot! o 'a ($self-slot-spec (lambda (self superfun) (+ 1 (superfun)))))
   (assert-equal! (.@ p e) '(2 2 3 7))
   ```

4. The `.setslot!` form is a variant of `.putslot!`
   where the slot name is an implicitly quoted constant.

5. The `.def!` form adds a slot definition after the fact
   to an existing object prototype, without changing the instance;
   it will only affect instances using the prototype
   if they haven’t used the previous definition yet,
   or are re-initialized with `uninstantiate-object!`.
   ```scheme
   (.def foo (x 1))
   (.def! foo y (x) (+ x 3))
   (assert-equal! (.get foo y) 4)
   ```

6. The `.putdefault!` function modifies the default value for a slot,
   without changing the instances that are already initialized.
   ```scheme
   (.def bar (x 1))
   (.putdefault! bar 'y 2)
   (assert-equal! (.get bar y) 2)
   ```

For reflection on what slots an object does or doesn’t define, two functions are available:
```scheme
(assert-equal! (.key? foo 'y) #t)
(def (sort-symbols symbols) (sort symbols (λ (a b) (string< (symbol->string a) (symbol->string b)))))
(assert-equal! (sort-symbols (.all-slots foo)) '(x y))
```

A short-hand for one or multiple nested checks of `.key?` with unquoted key is available:
```scheme
(.def baz (a (.o (b (.o (c 1))))))
(assert-equal! (.has? baz a b c) #t)
(assert-equal! (.has? baz a d) #f)
```

## Examples

### Simple definitions and usage

The following form defines a point with two coordinates `x` and `y`;
the first three empty lists stand for the omitted `self` variable,
the empty list of super-prototypes, and the empty list of extra slots:
```scheme
(def my-point (.o (x 3) (y 4)))
```
Similarly, here is a prototype object for a colored object,
using the short-hand `.def` special form:
```scheme
(.def blued (color 'blue))
```
The two can be combined in a single object using the function `.mix`:
```scheme
(def my-colored-point (.mix blued my-point))
```
You can verify that the slots have the expected values:
```scheme
(assert-equal! (.ref my-colored-point 'x) 3)
(assert-equal! (.ref my-colored-point 'y) 4)
(assert-equal! (.ref my-colored-point 'color) 'blue)
```
You could use `.get` instead of `.ref` to skip a quote:
```scheme
(assert-equal! (.get my-colored-point x) (.ref my-colored-point 'x))
```

### Simple mixins

This mixin defines (using `.o` syntax) a complex number `x+iy`
for an object that with slots `x` and `y`,
to be defined in a different mixin (note the use of `@` as an unused symbol for self):
```scheme
(def complex (.o (:: @ [] x y) (x+iy (+ x (* 0+1i y)))))
```
And this mixin defines (using `.def` syntax) polar coordinates for an object with a slot `x+iy`:
```scheme
(.def (polar @ [] x+iy) (rho (magnitude x+iy)) (theta (angle x+iy)))
```
You can mix these together and see POO at work:
```scheme
(assert-equal! (.get (.mix colored-point polar complex) rho) 5)
```

### More advanced slot definitions

A slot defined from the lexical scope:
```scheme
(let ((x 1) (y 2))
  (.def point (x) (y))
  (assert-equal! (map (cut .ref point <>) '(x y)) [1 2]))
```

A slot defined by modifying the inherited value:
```scheme
(.def gerbil-config
  (modules => prepend '(gerbil gambit)))
(def (prepend x y) (append y x))
(.def base-config
  (modules '(kernel stdlib init)))
(assert-equal! (.get (.mix gerbil-config base-config) modules)
               '(gerbil gambit kernel stdlib init))
```

A slot defined by conditionally using the inherited computation:
```scheme
(.def (hello @ [] name)
  (language 'en)
  (greeting (format greeting-fmt name))
  (greeting-fmt "hello, ~a"))
(defpoo (localize-hello @ [hello] language)
  (name "poo")
  (greeting-fmt (next) (if (eq? language 'fr) "salut, ~a" (next))))
(defpoo (french-hello @ localize-hello)
  (language 'fr))
(assert-equal! (.get localize-hello greeting) "hello, poo")
(assert-equal! (.get french-hello greeting) "salut, poo")
```

### Further examples

There are more examples are in the file [`object-test.ss`](../t/objects/object-test.ss).

## Future Features

There are infinitely many possible improvements. See [`TODO.md`](TODO.md) for a few salient ones.

## Implementation Notes

TODO: document default slot values, mutiple inheritance, etc.


## Protected read checkpoints

`(call-with-current-slot-reads roots action)` validates the original issued
read DAG, then calls `action` once with the number of distinct selected read
records. The count exposes no mutable traversal or receiver-protection table.
Repeated roots and shared dependencies retain their original record identity
and traversal order. Genuine temporary cache-miss records remain valid without
being installed in a receiver's read cache.

The producer authenticates issuance before live metadata and freshness, protects
the selected receivers and their ancestors during the action, and authenticates
the complete support again before a successful return. Empty support still calls
the action once. Multiple values and original exceptions are preserved; nested
protection unwinds independently. This operation does not deliver semantic reads
to enclosing observers. Use `reobserve-slot-reads!` when read delivery is required.

Only structural traversal preparation uses the existing receiver-local POO cache.
Every checkpoint authenticates again; a previous success grants no later approval.
External source checks remain the consumer's responsibility before/after effect
boundaries and at final return. Effects are not rolled back by a failed checkpoint.

The exact native `values` and `void` result paths authenticate every issued
record in the traversal before checking live routes and values. A fixed
result returns after one live pass. A checkpoint procedure retains the
independent return check and selected-receiver protection.
[Lean slot observation proof](https://github.com/tao3k/lean-poo/commit/f332e7c01007ebbc6f300a73003f4a318b3f254c).

In a local native paired probe, each of four windows replayed the same
2,048 records 100 times. CPU time for the protected identity procedure was
434.5 and 428.7 ms. The fixed count took 193.8 and 242.2 ms, with equal
counts and zero GC in all four windows. The issued-read suite covered
forgery ordering, genuine misses, nested protection and callback return
checks.

Omitting the fixed-result live check returned a count for stale support.
The paired issued-read control refused that result.

## Staged Records, Record Templates, and Native Interfaces

`Record.` extends `Class.` for POO prototype records with per-field pure lenses
(`.field-lens`), canonical finite row-syntax projection (`.row-syntax` via
`poo-type->row-syntax`), structural subtyping (`record-subtype?`), and contract
projection (`record->contract`). `Record` accepts an optional boolean `sealed:`
policy without colliding with a field declared as `sealed: [Type ...]`.

`StructRecord.` pairs a compiled Gerbil `defstruct` or `defclass` carrier with a
first-class POO `Type` descriptor (`ClassType.` subtype) carrying precomputed
slot accessors and mutators, zero-copy validation (`.validate`), structured
diagnostics (`.diagnose`), JSON/binary/s-expression/tuple codecs, pure
`struct-copy` field lenses (`.field-lens`), Class-style to Typeclass-style
object conversion (`.object<-` / `.<-object`), nominal subtyping
(`nominal-class-subtype?`), finite row subtyping (`record-subtype?`), and native
property-based test generation (`check-property` / `generator`).

`defrecord` defines the compiled Gerbil carrier (sealed `defstruct` when
`sealed: #t` with single inheritance, open `defstruct` for single inheritance,
or `defclass` for multiple inheritance) with conservative static slot type
annotations alongside the corresponding `<Name>.` `StructRecord.` descriptor
from a single declaration:

```scheme
(defrecord Point ((x : UInt) (y : UInt)) sealed: #t)
(defrecord (Point3D Point) ((z : Integer)) sealed: #t)
```

`defrecord-template` and `defrecord-instance` build on Gerbil's `deftemplate`
and `definstance` to specialize parametric staged record families into distinct
compiled carriers and `StructRecord.` descriptors.

POO objects and type descriptors implement native Gerbil interfaces (`PooObject`,
`PooType`, `PooCodec`, `PooLens`, `PooPrism`, exported via `interface-out` from
`:clan/poo/type`) with extension methods (`valid?`, `gerbil-type`,
`roundtrip-bytes`, `modify`, `compose-lens`, `matching?`, `preview-or`,
`modify-if`, `compose-prism`, `iter`), allowing typed Gerbil callers to use
dotted interface dispatch while preserving POO's dynamic prototype semantics
and slot-read observation.

## Staged Algebraic Sums, Optics, and Exhaustive Matching

`StructSum.` is the staged algebraic sum dual of `StructRecord.`: it pairs a
compiled Gerbil abstract base struct and sealed final variant structs (each with
its own `StructRecord.` descriptor) with a first-class POO descriptor supporting
zero-copy validation, structured diagnostics, JSON/binary/s-expression codecs,
bidirectional conversion to open POO `Sum` objects (`.object<-` / `.<-object`),
canonical finite row-syntax projection (`.row-syntax` and `sum-subtype?`),
variant prisms (`.variant-prism`), and property-based test generation
(`check-property`).

`defsum` defines the abstract base struct, sealed variant structs, per-variant
`StructRecord.` descriptors, native Gerbil union alias (`<Name>::U`),
`<Name>.` `StructSum.` descriptor, and compile-time variant metadata from a
single declaration:

```scheme
(defsum Shape
  (Circle (radius : Real))
  (Rect (w : Real) (h : Real))
  (Origin))

(match-sum Shape s
  ((Circle r) (* r r))
  ((Rect w h) (* w h))
  ((Origin) 0))
```

`match-sum` validates variant names, duplicate clauses, and exhaustiveness at
compile time before expanding directly into Gerbil's native `match`.
`defsum-template` and `defsum-instance` lift parametric algebraic sums onto
Gerbil's `deftemplate` and `definstance` while preserving nominal isolation
across concrete instances.

First-class optics extend `Lens` with:
- `Prism.` (`prism-of`, `.preview` returning `:std/struct/option` `Some` / `#f`
  so `#f` payloads preserve both Prism laws, `.review`, `.matching?`,
  `.modify-if`, `.compose`) and the native `PooPrism` interface;
- `SkewLens.` (`skew-lens-of`, `id-skew-lens`, `lens->skew-lens`, `.compose`,
  `focus-extension`) for asymmetric modular-extension refocusing;
- `field-lens*` for composing typed field lenses down nested `Record.` /
  `StructRecord.` chains, `record-update` for pure validated `struct-copy`
  updates, and `in-object` / `PooObject-iter` for native `:std/iter` traversal.

## First-Class Method Combinations and Monadic Composition

`:clan/poo/mop/methods/protocol` elevates method combinations from standalone
functions into a first-class POO MOP prototype hierarchy (`MethodCombination.`)
and native Gerbil interface (`PooMethodCombination`), directly unifying
prototype `.defgeneric ... combination:`, `MethodDeclaration.` fragments
(`qualified-fragment`, `method-combination`), and sparse multi-dispatch
(`dispatch.with-combination`, `dispatch.prepared-with-combination`):

- **Standard, Forwarding, Inner, and Simula Prototypes**: `StandardCombination.`,
  `ForwardingCombination.`, `InnerCombination.`, and `SimulaCombination.` share
  single-pass qualifier partitioning, empty-layer core specialization, and
  revision-verified prepared combiner caching (invalidated immediately on
  contribution, list-spine, type, policy, or group revision changes).
- **Extended Simple Method Combinations**: `SimpleCombination.` and
  `SimplePolicy.` support `sum` (`+`), `product` (`*`), `progn-policy`,
  `collect` (`list`), O(n) linear persistent `append-policy`, `all-policy`
  (`and`), `any-policy` (`or`), `last-policy`, `maximum`, and `minimum`, with
  `order:` (`'most-specific-first` / `'most-specific-last`), named `qualifier:`,
  and `identity-with-one-argument?: #t` multiple-value passthrough.
- **Declarative User-Defined Multi-Group Combinations**: `QualifierGroup.` and
  `QualifiedCombination.` partition contributions in one O(M + G) vector-bucketed
  pass with exact symbol, list, predicate, and wildcard (`'*`) matchers,
  per-group ordering, and required-group enforcement—powering built-in
  `layered-standard-combination` (`outer-around` → `around` → `before` →
  `primary` → reversed `after`) and `simula-qualified-combination`.
- **Pure Functional Monadic Combinations**: `Monad.` (`IdentityMonad.`,
  `OptionMonad.`, `ResultMonad.`, `StateMonad.`, `ListMonad.`) and
  `MonadicCombination.` execute standard `around` / `before` / `primary` /
  reversed `after` chains inside any user-chosen monad, short-circuiting cleanly
  on `before` or `primary` failures and threading pure state in chronological
  order.

## Subjective Dispatch, Algebraic Effects, and Orthogonal Protocols

Building on `MethodCombination.` and Gerbil v0.19.1 native `:std/control`,
`:std/monad`, `:std/interface`, and `:std/instance`:

- **Direct-Style Algebraic Effect & Delimited-Control Combinations**
  (`:clan/poo/mop/methods/effects`): `YieldResult`, `AbortCombination`,
  `ChooseBranch`, and zero-capture `tail:` `AskSubject` realize LTUO Ch. 9's
  delimited-control method-combination duality (`FirstYieldCombination.`
  short-circuiting on first yield vs `AllYieldCombination.` collecting every
  yield from the same direct-style methods), `AbortableStandardCombination.`,
  multishot `NondetCombination.`, general `EffectCombination.`, and
  `poo-monad<-std` / `std-monadic-combination` for native `:std/monad` instances
  with `du` do-notation.
- **Subjective Dispatch** (`:clan/poo/mop/methods/subjective`):
  `SubjectiveGeneric.` and `PooSubjective` add an implicit context dispatch axis
  in `'first` (highest override priority) or `'last` (tie-breaker) position over
  any `MethodCombination.` with pure `ReaderT`/`StateT` cache threading
  (`subjective-run`, `with-subject`, Racket-style `with-subject*`, `scope-call`,
  and zero-capture `AskSubject`).
- **Orthogonal Protocols & Calling Conventions**
  (`:clan/poo/mop/methods/orthogonal`, `:clan/poo/mop/methods/conventions`):
  `OrthogonalProtocol.` / `PooOrthogonalProtocol` (O(1) `eq`-table backed with
  revision-checked evidence fast path and zero-allocation warm cache hits),
  Racket-style `defprotocol`, `extend-protocol`, standalone retroactive "orphan"
  bundles (`defprotocol-extension`, `apply-protocol-extension`),
  `compose-protocols`, non-invoking conformance checks (`protocol-satisfied?`,
  `protocol-missing-operations`), declarative `defcombination`, abstract
  `CallingConvention.` / `PooCallingConvention` (`UncurriedConvention.`,
  `CurriedConvention.`, `RestConvention.`, `OptionalKeywordConvention.` with
  curried-required + optional + keyword + rest support, `GenericWithConvention.`,
  `adapt-dispatcher`), and `clos-method-combination<-protocol` lifting any POO
  `MethodCombination.` directly into CLOS `clos-generic-function`.
- **Generalized Specializers & Direct-Style Algebraic `CallNext`**
  (`:clan/poo/mop/methods/specializers`, `:clan/poo/mop/methods/effects`):
  first-class `Specializer.` / `PooSpecializer` MOP hierarchy
  (`EqlSpecializer.` > `PredicateSpecializer.` > `PrototypeSpecializer.` >
  `AnySpecializer.`) with Cecil-style base + conjunctive predicate subsumption
  (`and-spec`), sparse `MethodIndex` base-key pruning, Racket-style
  `defspecializer-generic` / `extend-specializer-generic`; zero-capture `tail:`
  algebraic `CallNext` / `NextMethod?` (`DirectCallNextCombination.`,
  `make-tail-replacement-validator` enforcing applicable-tail equivalence on
  replacement arguments), and O(1) `:std/control` continuation-mark tracing
  (`TraceCombination.`, `with-method-trace`, `current-method-trace`).
- **Nested Prototype Families & C4 Diamond Family Composition**
  (`:clan/poo/mop/methods/families`): first-class `NestedFamily.` /
  `PooNestedFamily` supporting mutually related nested prototypes parameterized
  by late-bound outer family self, outer C4 linearization over family diamonds
  without duplicating shared base contributions (`poi-mix`), non-monotonic
  `replace:` barriers lifting BETA's monotonicity restriction, `combine:`
  method-combination-governed nested operations, `SkewLens.` member refocusing
  (`family-member-skew-lens`, `focus-family-extension`), and Racket-style
  `deffamily` / `extend-family` / `family-instantiate` macros.
- **First-Class Method Dictionaries, Combination Combinators, & Subjective
  Specializers** (`:clan/poo/mop/methods/dictionaries`): `MethodDictionary.` /
  `PooMethodDictionary` with `protocol->dictionary` and
  `specializer-generic->dictionary` static witness extraction achieving verified
  semantic parity with dynamic dispatch, static ilk closure specialization
  (`dictionary-specialize`), sealing/merging, implicit witness scoping
  (`defdictionary`, `with-dictionary`, `dict-invoke`); compositional
  `MethodCombination.` combinators (`filter-combination`, `around-combination`,
  `guard-combination`, `map-result-combination`, `fallback-combination`,
  `compose-combination-transformers`); and `SubjectiveSpecializerGeneric.`
  unifying subjective dispatch priority with EQL/predicate specializers across
  both execution subject and arguments.
- **Pure Functional Retroactive Generic Suites (Eager vs Lazy)**
  (`:clan/poo/mop/methods/retroactive`): immutable `OpenGenericSuite.` /
  `PooOpenGenericSuite` and `ClosedSuite.` / `PooClosedGenericSuite` supporting
  pure retroactive method addition (`suite-extend`, `suite-extend-many`,
  `suite-merge`, `suite-transform-combination`) over arbitrary
  `MethodCombination.`s with both eager snapshot closure (`suite-close-eager`)
  and lazy open-recursion fixpoint closure (`suite-close-lazy`, call-by-need
  `retro-method-lazy` factories), dynamic Reader-Monad scoping (`current-suite`,
  `with-suite`, `with-extended-suite`, `open-invoke`), and Racket-style
  `defopen-suite` / `extend-open-suite` macros.
- **BETA Suffix vs Newspeak Flattened-Mixin Family Strategies & Structural
  Family Contracts** (`:clan/poo/mop/methods/families`,
  `:clan/poo/mop/methods/family-contracts`): `NestedFamily.` supports `suffix?:`
  C4 suffix constraints, `strategy: 'mixin-flatten` comparison mode, structural
  predicates (`family-single-inheritance?`, `family-tree-dag?`,
  `family-monotonic?`), lock-free single-slot MRU member lookup, and first-class
  `FamilyContract.` / `PooFamilyContract` (`deffamily-contract`,
  `family-conforms?`, `assert-family-conforms!`, `family-matches-beta-suffix?`,
  `family-matches-newspeak-mixins?`).



