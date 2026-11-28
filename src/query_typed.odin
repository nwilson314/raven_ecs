package ecs

// Queries return mutable component pointers in the requested type order.
// Defer structural changes until iteration is complete.
query_typed :: proc {query_one, query_two, query_three, query_four}
next_typed :: proc {next_one, next_two, next_three, next_four}
query_collect_typed :: proc {query_collect_one, query_collect_two, query_collect_three, query_collect_four}

QueryOne :: struct($T: typeid) {
    pool: ^ComponentPool(T),
    cursor: int,
}

QueryTwo :: struct($A: typeid, $B: typeid) {
    a: ^ComponentPool(A),
    b: ^ComponentPool(B),
    source: ^BaseComponentPool,
    probe: ^BaseComponentPool,
    source_is_a: bool,
    cursor: int,
}

QueryThree :: struct($A: typeid, $B: typeid, $C: typeid) {
    join: QueryJoin(3),
}

QueryFour :: struct($A: typeid, $B: typeid, $C: typeid, $D: typeid) {
    join: QueryJoin(4),
}

@(private)
QueryJoin :: struct($N: int) {
    pools: [N]^BaseComponentPool,
    source_index: int,
    cursor: int,
}

@(private)
query_one :: #force_inline proc(world: ^World, $T: typeid) -> QueryOne(T) {
    return {pool = cast(^ComponentPool(T))world.pools[T]}
}

@(private)
query_two :: #force_inline proc(world: ^World, $A: typeid, $B: typeid) -> QueryTwo(A, B) {
    a := world.pools[A]
    b := world.pools[B]
    if a == nil || b == nil {
        return {}
    }

    it := QueryTwo(A, B){a = cast(^ComponentPool(A))a, b = cast(^ComponentPool(B))b}
    it.source_is_a = len(a.owners) <= len(b.owners)
    if it.source_is_a {
        it.source, it.probe = a, b
    } else {
        it.source, it.probe = b, a
    }
    return it
}

@(private)
query_three :: #force_inline proc(world: ^World, $A: typeid, $B: typeid, $C: typeid) -> QueryThree(A, B, C) {
    return {join = query_join(world, [3]typeid{A, B, C})}
}

@(private)
query_four :: #force_inline proc(world: ^World, $A: typeid, $B: typeid, $C: typeid, $D: typeid) -> QueryFour(A, B, C, D) {
    return {join = query_join(world, [4]typeid{A, B, C, D})}
}

@(private)
query_join :: #force_inline proc(world: ^World, types: [$N]typeid) -> QueryJoin(N) {
    it: QueryJoin(N)
    for T, j in types {
        pool := world.pools[T]
        if pool == nil {
            return {}
        }
        it.pools[j] = pool
        if len(pool.owners) < len(it.pools[it.source_index].owners) {
            it.source_index = j
        }
    }
    return it
}

@(private)
next_one :: #force_inline proc(it: ^QueryOne($T)) -> (entity: EntityID, component: ^T, ok: bool) {
    pool := it.pool
    if pool == nil || it.cursor >= len(pool.owners) {
        return EntityID(~u64(0)), nil, false
    }

    i := it.cursor
    it.cursor += 1
    return pool.owners[i], &pool.dense[i], true
}

@(private)
next_two :: #force_inline proc(it: ^QueryTwo($A, $B)) -> (entity: EntityID, a: ^A, b: ^B, ok: bool) {
    if it.source == nil {
        return EntityID(~u64(0)), nil, nil, false
    }

    for it.cursor < len(it.source.owners) {
        i := it.cursor
        it.cursor += 1
        candidate := it.source.owners[i]

        // A source owner is live, so the sparse index is enough to test membership.
        j := it.probe.sparse[entity_index(candidate)]
        if j < 0 {
            continue
        }

        if it.source_is_a {
            return candidate, &it.a.dense[i], &it.b.dense[j], true
        }
        return candidate, &it.a.dense[j], &it.b.dense[i], true
    }

    return EntityID(~u64(0)), nil, nil, false
}

@(private)
next_three :: #force_inline proc(it: ^QueryThree($A, $B, $C)) -> (entity: EntityID, a: ^A, b: ^B, c: ^C, ok: bool) {
    id, indices, matched := next_join(&it.join)
    if !matched {
        return id, nil, nil, nil, false
    }
    pools := &it.join.pools
    return id,
        &(cast(^ComponentPool(A))pools[0]).dense[indices[0]],
        &(cast(^ComponentPool(B))pools[1]).dense[indices[1]],
        &(cast(^ComponentPool(C))pools[2]).dense[indices[2]],
        true
}

@(private)
next_four :: #force_inline proc(it: ^QueryFour($A, $B, $C, $D)) -> (entity: EntityID, a: ^A, b: ^B, c: ^C, d: ^D, ok: bool) {
    id, indices, matched := next_join(&it.join)
    if !matched {
        return id, nil, nil, nil, nil, false
    }
    pools := &it.join.pools
    return id,
        &(cast(^ComponentPool(A))pools[0]).dense[indices[0]],
        &(cast(^ComponentPool(B))pools[1]).dense[indices[1]],
        &(cast(^ComponentPool(C))pools[2]).dense[indices[2]],
        &(cast(^ComponentPool(D))pools[3]).dense[indices[3]],
        true
}

@(private)
next_join :: #force_inline proc(it: ^QueryJoin($N)) -> (entity: EntityID, indices: [N]i64, ok: bool) {
    source_index := it.source_index
    source := it.pools[source_index]
    if source == nil {
        return EntityID(~u64(0)), {}, false
    }

    candidates: for it.cursor < len(source.owners) {
        i := it.cursor
        it.cursor += 1
        candidate := source.owners[i]
        index := entity_index(candidate)

        #unroll for j in 0..<N {
            if j == source_index {
                indices[j] = i64(i)
            } else {
                dense_index := it.pools[j].sparse[index]
                if dense_index < 0 {
                    continue candidates
                }
                indices[j] = dense_index
            }
        }
        return candidate, indices, true
    }
    return EntityID(~u64(0)), {}, false
}

@(private)
query_collect_one :: proc(world: ^World, $T: typeid) -> [dynamic]EntityID {
    it := query_typed(world, T)
    entities: [dynamic]EntityID
    for {
        entity, _, ok := next_typed(&it)
        if !ok {
            return entities
        }
        append(&entities, entity)
    }
}

@(private)
query_collect_two :: proc(world: ^World, $A: typeid, $B: typeid) -> [dynamic]EntityID {
    it := query_typed(world, A, B)
    entities: [dynamic]EntityID
    for {
        entity, _, _, ok := next_typed(&it)
        if !ok {
            return entities
        }
        append(&entities, entity)
    }
}

@(private)
query_collect_three :: proc(world: ^World, $A: typeid, $B: typeid, $C: typeid) -> [dynamic]EntityID {
    it := query_typed(world, A, B, C)
    return collect_join(&it.join)
}

@(private)
query_collect_four :: proc(world: ^World, $A: typeid, $B: typeid, $C: typeid, $D: typeid) -> [dynamic]EntityID {
    it := query_typed(world, A, B, C, D)
    return collect_join(&it.join)
}

@(private)
collect_join :: proc(it: ^QueryJoin($N)) -> [dynamic]EntityID {
    entities: [dynamic]EntityID
    for {
        entity, _, ok := next_join(it)
        if !ok {
            return entities
        }
        append(&entities, entity)
    }
}
