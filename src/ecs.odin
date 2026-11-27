package ecs


EntityID :: distinct u64

MAX_ENTITIES :: #config(RAVEN_MAX_ENTITIES, 100_000)
#assert(MAX_ENTITIES > 0 && MAX_ENTITIES <= 0xffff_ffff)

entity_index :: #force_inline proc(id: EntityID) -> u32 {
    return u32(u64(id) & 0xFFFFFFFF)
}

entity_generation :: #force_inline proc(id: EntityID) -> u32 {
    return u32(u64(id) >> 32)
}

make_entity_id :: #force_inline proc(index: u32, gen: u32) -> EntityID {
    return EntityID(u64(gen) << 32 | u64(index))
} 

World :: struct {
    free_list: [dynamic]EntityID,
    next: u32, // only tracks index
    generations: [dynamic]u32,
    pools: map[typeid]^BaseComponentPool,
}

destroy_world :: proc(world: ^World) {
    for _, pool in world.pools {
        pool.destroyer(pool)
    }
    delete(world.pools)
    delete(world.free_list)
    delete(world.generations)
}

make_entity :: proc(world: ^World) -> EntityID {
    if len(world.free_list) > 0 {
        id := world.free_list[len(world.free_list) - 1]
        resize(&world.free_list, len(world.free_list) - 1)
        return id // generation is already incremented during destroy
    }

    if world.next >= MAX_ENTITIES {
        panic("Exceeded MAX_ENTITIES limit")
    }

    index := world.next
    world.next += 1
    append(&world.generations, 0)
    return make_entity_id(index, 0)
}

destroy_entity :: proc(world: ^World, entity: EntityID) {
    if !is_alive(world, entity) {
        return
    }
    index := entity_index(entity)

    for _, pool in world.pools {
        if base_has(pool, entity) {
            pool.remover(pool, entity)
        }
    }

    world.generations[index] += 1
    append(&world.free_list, make_entity_id(index, world.generations[index]))
}

BaseComponentPool :: struct {
    owners: [dynamic]EntityID,
    sparse: [dynamic]i64,
    component_type: typeid,  // Store the component type for identification
    destroyer: proc(cp: ^BaseComponentPool),
    remover:   proc(pool: ^BaseComponentPool, entity: EntityID),
}

ComponentPool :: struct($T: typeid) {
    using base: BaseComponentPool,
    dense:      [dynamic]T,
}

create_component_pool :: proc(world: ^World, $T: typeid) -> ^ComponentPool(T) {
    sparse := make([dynamic]i64, MAX_ENTITIES)
    for i in 0..<MAX_ENTITIES {
        sparse[i] = -1
    }

    destroyer := proc(cp: ^BaseComponentPool) {
        pool := cast(^ComponentPool(T))cp
        delete(pool.dense)
        delete(pool.base.owners)
        delete(pool.base.sparse)
        free(pool)
    }
    remover := proc(pool: ^BaseComponentPool, entity: EntityID) {
        cp := cast(^ComponentPool(T))pool
        eidx := i64(entity_index(entity))
        idx := cp.base.sparse[eidx]
        last_idx := len(cp.dense) - 1
  
        if idx != i64(last_idx) {
            moved_entity := cp.base.owners[last_idx]
            cp.dense[idx] = cp.dense[last_idx]
            cp.base.owners[idx] = moved_entity
            cp.base.sparse[i64(entity_index(moved_entity))] = idx
        }
  
        resize(&cp.dense, last_idx)
        resize(&cp.base.owners, last_idx)
        cp.base.sparse[eidx] = -1
    }

    component_pool := new(ComponentPool(T))
    component_pool.base = BaseComponentPool{
        owners = {},
        sparse = sparse,
        component_type = T,  // Set the component type
        destroyer = destroyer,
        remover = remover,
    }

    register_component_pool(world, component_pool)

    return component_pool
}

register_component_pool :: proc(world: ^World, cp: ^ComponentPool($T)) {
    world.pools[T] = &cp.base
}

add :: proc(world: ^World, entity: EntityID, component: $T) {
    base_pool_ptr, pool_ok := world.pools[T]
    if !pool_ok || !is_alive(world, entity) {
        return
    }
    cp := cast(^ComponentPool(T))base_pool_ptr
    eidx := i64(entity_index(entity))

    // If entity already has this component, overwrite it
    existing := cp.base.sparse[eidx]
    if existing >= 0 && existing < i64(len(cp.dense)) {
        cp.dense[existing] = component
        return
    }
    
    idx := len(cp.dense)
    append(&cp.dense, component)
    append(&cp.base.owners, entity)
    cp.base.sparse[eidx] = i64(idx)
}

has :: proc(world: ^World, entity: EntityID, $T: typeid) -> bool {
    base_pool_ptr, ok := world.pools[T]
    if !ok {
        return false
    }
    return base_has(base_pool_ptr, entity)
}

get :: #force_inline proc(world: ^World, entity: EntityID, $T: typeid) -> (component: ^T, ok: bool) {
    pool, pool_ok := world.pools[T]
    if !pool_ok {
        return nil, false
    }
    return pool_get(cast(^ComponentPool(T))pool, entity)
}

remove :: #force_inline proc(world: ^World, entity: EntityID, $T: typeid) {
    pool, ok := world.pools[T]
    if ok && base_has(pool, entity) {
        pool.remover(pool, entity)
    }
}

@(private)
component_index :: #force_inline proc(pool: ^BaseComponentPool, entity: EntityID) -> i64 {
    index := entity_index(entity)
    if u64(index) >= u64(len(pool.sparse)) {
        return -1
    }
    dense_index := pool.sparse[index]
    if dense_index < 0 || pool.owners[dense_index] != entity {
        return -1
    }
    return dense_index
}

base_has :: #force_inline proc(pool: ^BaseComponentPool, entity: EntityID) -> bool {
    return component_index(pool, entity) >= 0
}

@(private)
pool_get :: #force_inline proc(pool: ^ComponentPool($T), entity: EntityID) -> (^T, bool) {
    idx := component_index(&pool.base, entity)
    if idx < 0 {
        return nil, false
    }
    return &pool.dense[idx], true
}

// --- Unified Query System ---

QueryIterator :: struct {
    pools:             [dynamic]^BaseComponentPool,
    source_pool_index: int,
    current_index:     int,
}

// Create a query iterator for entities with specific components
query :: proc(world: ^World, components: ..typeid) -> ^QueryIterator {
    it := new(QueryIterator)
    it.current_index = -1
    it.pools = make([dynamic]^BaseComponentPool)
    it.source_pool_index = -1

    min_len := 0
    
    for component_type, i in components {
        pool, ok := world.pools[component_type]

        if !ok {
            it.source_pool_index = -1
            return it
        }

        append(&it.pools, pool)

        pool_len := len(pool.owners) 
        if i == 0 || pool_len < min_len {
            min_len = pool_len
            it.source_pool_index = i
        }
    }

    return it
}

// Iterate through entities in the query
next :: proc(it: ^QueryIterator) -> (entity: EntityID, ok: bool) {
    if it.source_pool_index < 0 {
        return EntityID(~u64(0)), false
    }

    source_pool := it.pools[it.source_pool_index]

    for {
        it.current_index += 1
        if it.current_index >= len(source_pool.owners) {
            return EntityID(~u64(0)), false
        }

        entity_to_check := source_pool.owners[it.current_index]

        is_match := true
        for other_pool, j in it.pools {
            if j == it.source_pool_index {
                continue
            }
            idx := other_pool.sparse[i64(entity_index(entity_to_check))]
            if idx < 0 {
                is_match = false
                break
            }
        }

        if is_match {
            return entity_to_check, true
        }
    }
}

// Helper function to find which pool index a component type is in
find_pool_index :: proc(it: ^QueryIterator, $T: typeid) -> int {
    for i in 0..<len(it.pools) {
        // Check if this pool matches the component type
        if it.pools[i].component_type == T {
            return i
        }
    }
    return -1
}

// Get component directly from a query iterator
get_from_query :: proc(it: ^QueryIterator, entity: EntityID, $T: typeid) -> (component: ^T, ok: bool) {
    pool_index := find_pool_index(it, T)
    if pool_index < 0 {
        return nil, false
    }
    
    return pool_get(cast(^ComponentPool(T))it.pools[pool_index], entity)
}

// Clean up query iterator
destroy_iterator :: proc(it: ^QueryIterator) {
    if it == nil {
        return
    }
    delete(it.pools)
    free(it)
}

// Collect all entities with specific components
query_collect :: proc(world: ^World, components: ..typeid) -> [dynamic]EntityID {
    it := query(world, ..components)
    entities := make([dynamic]EntityID)
    for {
        entity, ok := next(it)
        if !ok {
            break
        }
        append(&entities, entity)
    }
    destroy_iterator(it)
    return entities
}

// Check if an entity is still valid (not destroyed)
is_alive :: proc(world: ^World, entity: EntityID) -> bool {
    index := entity_index(entity)
    if u64(index) >= u64(len(world.generations)) {
        return false
    }
    return world.generations[index] == entity_generation(entity)
}