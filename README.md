# Raven ECS

A high-performance Entity Component System (ECS) written in Odin, designed for game development and simulation applications.

## Features

- **Fast Entity Management**: Efficient entity creation/destruction with ID recycling
- **Generational IDs**: Component lookups check the full entity ID, including its generation
- **Component Pools**: Sparse set data structure for optimal memory layout and cache performance
- **Query System**: Fast iteration over entities with specific component combinations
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

Both `get` and `get_from_query` return `nil, false` for a stale ID. Calling `add`, `remove`, or `destroy_entity` with that ID leaves the replacement entity untouched. These checks apply when resolving an ID. A previously returned component pointer can become invalid when its pool grows or entries move.

### 5. Querying Entities

```odin
it := ecs.query(&world, Transform, Velocity)
defer ecs.destroy_iterator(it)

for {
    entity, ok := ecs.next(it)
    if !ok { break }

    transform, _ := ecs.get(&world, entity, Transform)
    velocity, _ := ecs.get(&world, entity, Velocity)

    transform.x += velocity.dx
    transform.y += velocity.dy
}
```

Use `get(&world, entity, T)` by default. It looks up the pool by type in the world, so you can use it with a stored entity ID or read another component outside the query’s filter.

In a frequently executed loop, you can also use `get_from_query(it, entity, T)`, for example `ecs.get_from_query(it, entity, Velocity)` in the loop above. It scans the iterator’s pools in query order, then performs the same owner check as `get`. A type omitted from the query returns `nil, false` even if the entity has that component. Measure the full loop on your target platform when choosing an accessor for performance.

A query returns zero matches if any requested component type has no registered pool. You can update component values during iteration. To remove components or destroy entities, collect the matches first. Removal moves the last entry into the vacated slot, so an active iterator can skip that entity.

#### Collect All Matching Entities

```odin
entities := ecs.query_collect(&world, Transform, Color)
defer delete(entities)

for entity in entities {
    ecs.destroy_entity(&world, entity)
}
```

## Performance

The repository benchmarks use 100,000 entities for the accessor comparison. Each frame visits every match, reads Position and Velocity, and updates Position. The timings below are for the whole loop, in native macOS arm64 builds with `-o:speed`. Each cell is the median of eight runs. Frame timings average 60 frames per run.

| Repository benchmark | Before stale-ID fix (d8381ac) | With stale-ID fix |
|---|---:|---:|
| Pure iteration | 0.323 ms/frame | 0.319 ms/frame |
| Update using `get` | 0.613 ms/frame | 0.712 ms/frame |
| Update using `get_from_query` | 0.517 ms/frame | 0.711 ms/frame |
| Add and remove both components on every entity | 4.58 ms total | 4.77 ms total |

The two accessors took nearly identical time in the repository’s two-type benchmark after the fix. A separate local experiment used six registered types on every entity, updated the same two components in the same world, and alternated which accessor ran first.

| Query in the six-type world | `get` (ms/frame) | `get_from_query` (ms/frame) |
|---|---:|---:|
| Query only Position and Velocity | 1.32 | 0.70 |
| Query all six, Position and Velocity first | 1.61 | 1.07 |
| Query all six, Position and Velocity last | 1.59 | 1.31 |

Moving the two accessed types to the end of the query increased the full-loop time for `get_from_query`. Its advantage varied with the workload. Browser and WebAssembly timings were outside the scope of these measurements.

Run the repository benchmarks and tests locally with `odin test tests/ -o:speed -define:ODIN_TEST_THREADS=1`.

### Complexity

| Operation | Complexity |
|---|---|
| Entity creation | O(1) amortized |
| Component add | O(1) amortized |
| World component get/has | O(1) average |
| Get component from query | O(k) worst case for k queried types |
| Component remove | O(1) swap-and-pop |
| Query iteration | O(n × k) worst case for n entities in the smallest pool and k queried types |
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
| `query(&world, ..types)` | Create iterator for entities matching all types |
| `next(it)` | Advance iterator, returns `(EntityID, bool)` |
| `get_from_query(it, entity, T)` | Get a component of a type requested by this iterator, returning `(^T, bool)` |
| `destroy_iterator(it)` | Free iterator memory |
| `query_collect(&world, ..types)` | Collect all matching entities into a dynamic array |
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
odin build tests/main.odin
```
