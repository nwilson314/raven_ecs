# Raven ECS

A high-performance Entity Component System (ECS) written in Odin, designed for game development and simulation applications.

## Features

- **Fast Entity Management**: Efficient entity creation/destruction with ID recycling
- **Generational IDs**: Component lookups check the full entity ID, including its generation
- **Component Pools**: Sparse set data structure for optimal memory layout and cache performance
- **Queries**: Variadic filters and allocation-free typed iterators for one to four components
- **Type Safe**: Leverages Odin's type system for compile-time safety
- **Safe by Default**: Bounds checks on unregistered components, duplicate add protection, MAX_ENTITIES enforcement

## Installation

The recommended way to use Raven ECS in your own project is by adding it as a git submodule.

From the root of your project's repository, run the following command:

```bash
git submodule add https://github.com/nwilson314/raven_ecs.git vendor/raven_ecs
```

Then, when you compile your project, you need to tell the Odin compiler where to find the `raven` collection:

```bash
odin build . -collection:raven=vendor/raven_ecs
```

Finally, you can import and use the library in your code:

```odin
import ecs "raven:src"

// Create a world
world := ecs.World{}
defer ecs.destroy_world(&world)

// Create component pools for each component type
ecs.create_component_pool(&world, Transform)
ecs.create_component_pool(&world, Velocity)
```

### Updating the Submodule

To pull the latest changes from the Raven ECS repository into your project:

```bash
git submodule update --remote vendor/raven_ecs
```

## Architecture

The ECS uses a **sparse set** data structure where:
- **Dense arrays** store actual component data and entity owners
- **Sparse arrays** provide O(1) entity-to-index lookups
- **Component pools** are created per component type
- **Entity IDs** use generational indexing — the lower 32 bits are the entity index and the upper 32 bits are a generation counter, incremented each time an ID is recycled

## Basic Usage

### 1. Define Components

```odin
Transform :: struct {
    x, y: f32,
}

Velocity :: struct {
    dx, dy: f32,
}

Color :: struct {
    r, g, b, a: u8,
}
```

### 2. Setup

```odin
world := ecs.World{}
defer ecs.destroy_world(&world)

// Register component pools (once per type)
ecs.create_component_pool(&world, Transform)
ecs.create_component_pool(&world, Velocity)
ecs.create_component_pool(&world, Color)
```

### 3. Entity Management

```odin
// Create an entity
entity := ecs.make_entity(&world)

// Add components
ecs.add(&world, entity, Transform{100, 200})
ecs.add(&world, entity, Velocity{5, 3})

// Adding the same component again overwrites the existing value
ecs.add(&world, entity, Transform{300, 400})

// Check if entity has a component
if ecs.has(&world, entity, Transform) {
    // ...
}

// Get a component (returns pointer for in-place mutation)
if transform, ok := ecs.get(&world, entity, Transform); ok {
    transform.x += 10
}

// Remove a component
ecs.remove(&world, entity, Velocity)

// Destroy an entity (removes all components, recycles ID)
ecs.destroy_entity(&world, entity)
```

### 4. Generational IDs

Store the entity ID for a long-lived reference, such as a snare’s target rabbit. Look up its component when you need it. Destroying the entity invalidates its ID immediately, and a replacement can reuse the same slot with a new generation.

```odin
enemy := ecs.make_entity(&world)
ecs.add(&world, enemy, Transform{0, 0})

// Store a reference
target := enemy

// Enemy gets destroyed and ID is recycled
ecs.destroy_entity(&world, enemy)
new_entity := ecs.make_entity(&world)
ecs.add(&world, new_entity, Transform{5, 5})

// The old reference is now stale — it won't accidentally hit the new entity
ecs.has(&world, target, Transform)   // returns false
ecs.get(&world, target, Transform)   // returns nil, false

// Check if a reference is still valid
ecs.is_alive(&world, target)         // returns false
```

`get` and `get_from_query` return `nil, false` for a stale ID. Calling `add`, `remove`, or `destroy_entity` with that ID leaves the replacement entity untouched. These checks apply when resolving an ID. A previously returned component pointer can become invalid when its pool grows or entries move.

### 5. Querying Entities

Use `query_typed` for one to four required component types known at compile time. Use `query` with `get` for larger queries or component lists assembled at runtime. In either query loop, use `get` for optional components so they have no effect on matching.

```odin
it := ecs.query_typed(&world, Transform, Velocity)

for {
    entity, transform, velocity, ok := ecs.next_typed(&it)
    if !ok { break }

    transform.x += velocity.dx
    transform.y += velocity.dy

    if color, found := ecs.get(&world, entity, Color); found {
        color.a = 255
    }
}
```

Each successful call to `next_typed(&it)` returns the entity ID, a mutable pointer for each requested component in the same order, and `true`. Use `_` to discard a result for a tag component.

The typed iterator is a value and needs no cleanup. Either query API returns zero matches if any requested pool is missing. Update component values in the loop and defer adding or removing components, destroying entities, or changing pools until after iteration. Structural changes can invalidate component pointers and move entries past the iterator.

#### Variadic Queries

Pass the required types to `query(&world, ..types)`. Advance it with `next(it)` to get an entity ID and a success flag, fetch the components you need with `get`, and release the iterator with `destroy_iterator(it)`.

#### Collect All Matching Entities

```odin
entities := ecs.query_collect_typed(&world, Transform, Color)
defer delete(entities)

for entity in entities {
    ecs.destroy_entity(&world, entity)
}
```

Use `query_collect` with a larger or runtime-selected list. Both collectors return entity IDs in a dynamic array owned by the caller.

## Performance

These update loops read every requested component and update `Position` for 100,000 matching entities. Timings are from macOS arm64 with `-o:speed`, in milliseconds per frame. Each result is the median of seven 60-frame samples after warmup.

| Required components | Variadic + `get` | Typed |
|---|---:|---:|
| 3 | 0.853 | 0.252 |
| 4 | 1.133 | 0.340 |

Run the benchmarks and tests with `odin test tests/ -o:speed -define:ODIN_TEST_THREADS=1`. The benchmark suite also reports the `get_from_query` comparison. [Benchmark source](tests/benchmark.odin)

### Complexity

| Operation | Complexity |
|---|---|
| Entity creation | O(1) amortized |
| Component add | O(1) amortized |
| World component get/has | O(1) average |
| Component remove | O(1) swap-and-pop |
| Typed query iteration | O(n) for n entities in the smallest queried pool, with up to four types |
| Variadic query iteration | O(n × k) for n entities in the smallest queried pool and k required types |
| Entity destruction | O(p) where p = number of registered component types |

## API Reference

| Proc | Description |
|---|---|
| `make_entity(&world)` | Create a new entity (panics if MAX_ENTITIES exceeded) |
| `destroy_entity(&world, entity)` | Destroy entity, remove all components, recycle ID |
| `is_alive(&world, entity)` | Check if an entity reference is still valid |
| `add(&world, entity, component)` | Add a component (overwrites if already present) |
| `get(&world, entity, T)` | Get pointer to component, returns `(^T, bool)` |
| `has(&world, entity, T)` | Check if entity has component |
| `remove(&world, entity, T)` | Remove a component |
| `query(&world, ..types)` | Create a variadic iterator for entities matching every requested type |
| `next(it)` | Advance a variadic iterator and return the entity ID and a success flag |
| `get_from_query(it, entity, T)` | Compatibility helper that looks up a component of a type requested by a variadic query |
| `destroy_iterator(it)` | Free a variadic iterator |
| `query_typed(&world, T, ...)` | Create a typed iterator for one to four required types |
| `next_typed(&it)` | Return the entity ID, a pointer per requested type, and a success flag |
| `query_collect(&world, ..types)` | Collect matching entity IDs for any number of required types |
| `query_collect_typed(&world, T, ...)` | Collect matching entity IDs for one to four required types |
| `create_component_pool(&world, T)` | Register a component type (once per type) |
| `destroy_world(&world)` | Free all pools and world resources |
| `entity_index(id)` | Extract the index portion of an EntityID |
| `entity_generation(id)` | Extract the generation portion of an EntityID |

## Limitations

- Each world supports 100,000 entities by default. Set the limit at compile time with e.g. `-define:RAVEN_MAX_ENTITIES=8192`. Each registered component type allocates 8 bytes per entity slot for its sparse index (800,000 bytes at the default limit), plus storage for its owners and component values.
- Component types must be known at compile time
- No built-in serialization
- No built-in systems scheduler — systems are just procs that call `query`

## Building and Testing

```bash
# Run tests
odin test tests/

# Run tests with memory leak detection (on by default) and reporting
odin test tests/ -o:speed -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true

# Build the Raylib demo
odin build tests/main.odin -file
```
