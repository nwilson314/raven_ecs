package main

import "core:testing"
import "core:slice"
import ecs "../src"

@(test)
test_entity_lifecycle :: proc(t: ^testing.T) {
    world: ecs.World

    // 1. Test making a new entity
    entity1 := ecs.make_entity(&world)
    testing.expect(t, ecs.entity_index(entity1) == 0, "First entity should have index 0")
    testing.expect(t, ecs.entity_generation(entity1) == 0, "First entity should have generation 0")
    testing.expect(t, world.next == 1, "World.next should be incremented to 1")

    // 2. Test making another entity
    entity2 := ecs.make_entity(&world)
    testing.expect(t, ecs.entity_index(entity2) == 1, "Second entity should have index 1")
    testing.expect(t, world.next == 2, "World.next should be incremented to 2")

    // 3. Destroy the first entity
    ecs.destroy_entity(&world, entity1)
    testing.expect(t, len(world.free_list) == 1, "Free list should contain 1 element")
    testing.expect(t, ecs.entity_index(world.free_list[0]) == ecs.entity_index(entity1), "Free list should contain the destroyed entity index")
    testing.expect(t, ecs.entity_generation(world.free_list[0]) == 1, "Free list entry should have bumped generation")

    // 4. Create a new entity, it should recycle the index but with a new generation
    entity3 := ecs.make_entity(&world)
    testing.expect(t, ecs.entity_index(entity3) == ecs.entity_index(entity1), "New entity should recycle the index")
    testing.expect(t, ecs.entity_generation(entity3) == 1, "Recycled entity should have generation 1")
    testing.expect(t, entity3 != entity1, "Recycled entity should NOT equal the old entity (different generation)")
    testing.expect(t, len(world.free_list) == 0, "Free list should be empty after recycling")
    testing.expect(t, world.next == 2, "World.next should not be incremented when recycling")

    // 5. Clean up the world
    ecs.destroy_world(&world)
}



@(test)
test_component_lifecycle :: proc(t: ^testing.T) {
    world: ecs.World
    ecs.create_component_pool(&world, Position)

    // 1. Create entities
    entity1 := ecs.make_entity(&world)
    entity2 := ecs.make_entity(&world)

    // 2. Add components
    ecs.add(&world, entity1, Position{10, 20})
    ecs.add(&world, entity2, Position{30, 40})

    testing.expect(t, ecs.has(&world, entity1, Position), "Entity1 should have a Position component")
    testing.expect(t, ecs.has(&world, entity2, Position), "Entity2 should have a Position component")

    // 3. Get components
    pos1, _ := ecs.get(&world, entity1, Position)
    testing.expect(t, pos1.x == 10 && pos1.y == 20, "Position data for entity1 is incorrect")

    // 4. Remove a component
    ecs.remove(&world, entity1, Position)
    testing.expect(t, !ecs.has(&world, entity1, Position), "Entity1 should not have a Position component after removal")

    // 5. Verify swap-and-pop
    pos2, _ := ecs.get(&world, entity2, Position)
    testing.expect(t, pos2.x == 30 && pos2.y == 40, "Position data for entity2 should be unchanged after removing entity1's component")

    // 6. Clean up
    ecs.destroy_world(&world)
}

@(test)
test_query_collect :: proc(t: ^testing.T) {
    world: ecs.World
    ecs.create_component_pool(&world, Position)
    ecs.create_component_pool(&world, Velocity)

    // Entity 1: Has Position only
    e1 := ecs.make_entity(&world)
    ecs.add(&world, e1, Position{1, 1})

    // Entity 2: Has Position and Velocity
    e2 := ecs.make_entity(&world)
    ecs.add(&world, e2, Position{2, 2})
    ecs.add(&world, e2, Velocity{2, 2})

    // Entity 3: Has Position and Velocity
    e3 := ecs.make_entity(&world)
    ecs.add(&world, e3, Position{3, 3})
    ecs.add(&world, e3, Velocity{3, 3})

    // Collect entities with both components
    collected_entities := ecs.query_collect(&world, Position, Velocity)
    defer delete(collected_entities)

    testing.expect_value(t, len(collected_entities), 2)

    // Check that the correct entities were found
    found_e2 := false
    found_e3 := false
    for entity in collected_entities {
        if entity == e2 { found_e2 = true }
        if entity == e3 { found_e3 = true }
    }
    testing.expect(t, found_e2 && found_e3, "Did not collect the correct entities")

    typed := ecs.query_collect_typed(&world, Position, Velocity)
    defer delete(typed)
    testing.expect(t, slice.equal(typed[:], collected_entities[:]))

    // Clean up
    ecs.destroy_world(&world)
}

@(test)
test_destroy_entity_removes_components :: proc(t: ^testing.T) {
    world: ecs.World
    ecs.create_component_pool(&world, Position)

    // 1. Create and destroy an entity
    e1 := ecs.make_entity(&world)
    ecs.add(&world, e1, Position{1, 1})
    testing.expect(t, ecs.has(&world, e1, Position), "Entity should have component before being destroyed")

    ecs.destroy_entity(&world, e1)

    // 2. Create a new entity, which should reuse the index of e1
    e2 := ecs.make_entity(&world)

    // 3. The recycled entity has the same index but different generation
    testing.expect(t, ecs.entity_index(e1) == ecs.entity_index(e2), "New entity should reuse the index")
    testing.expect(t, e1 != e2, "New entity should not equal old entity (different generation)")
    testing.expect(t, !ecs.has(&world, e2, Position), "New entity should not have component from destroyed entity")

    // 4. Verify stale reference doesn't work
    testing.expect(t, !ecs.has(&world, e1, Position), "Stale reference should not have component")

    // Clean up
    ecs.destroy_world(&world)
}

@(test)
test_typed_query_returns_matching_components :: proc(t: ^testing.T) {
    world: ecs.World
    defer ecs.destroy_world(&world)
    ecs.create_component_pool(&world, Position)
    ecs.create_component_pool(&world, Velocity)

    ecs.add(&world, ecs.make_entity(&world), Position{10, 20})
    ecs.add(&world, ecs.make_entity(&world), Position{30, 40})
    ecs.add(&world, ecs.make_entity(&world), Velocity{1, 2})
    matched := ecs.make_entity(&world)
    ecs.add(&world, matched, Position{50, 60})
    ecs.add(&world, matched, Velocity{5, 3})

    // Velocity is smaller. The output order follows the requested types.
    it := ecs.query_typed(&world, Position, Velocity)
    entity, pos, vel, ok := ecs.next_typed(&it)
    if !testing.expect(t, ok && entity == matched && pos != nil && vel != nil) {
        return
    }
    testing.expect_value(t, pos^, Position{50, 60})
    testing.expect_value(t, vel^, Velocity{5, 3})
    pos.x += vel.dx
    pos.y += vel.dy

    reverse := ecs.query_typed(&world, Velocity, Position)
    reverse_entity, reverse_vel, reverse_pos, reverse_ok := ecs.next_typed(&reverse)
    testing.expect(t, reverse_ok && reverse_entity == matched && reverse_vel == vel && reverse_pos == pos)
    stored, found := ecs.get(&world, matched, Position)
    testing.expect(t, found && stored^ == Position{55, 63})

    _, pos, vel, ok = ecs.next_typed(&it)
    testing.expect(t, !ok && pos == nil && vel == nil)
}

@(test)
test_typed_query_with_tag :: proc(t: ^testing.T) {
    Player :: struct {}
    world: ecs.World
    defer ecs.destroy_world(&world)
    ecs.create_component_pool(&world, Position)
    ecs.create_component_pool(&world, Player)

    other := ecs.make_entity(&world)
    ecs.add(&world, other, Position{10, 20})
    player := ecs.make_entity(&world)
    ecs.add(&world, player, Position{50, 60})
    ecs.add(&world, player, Player{})

    it := ecs.query_typed(&world, Position, Player)
    entity, pos, _, ok := ecs.next_typed(&it)
    testing.expect(t, ok && entity == player && pos != nil && pos^ == Position{50, 60})
    _, _, _, ok = ecs.next_typed(&it)
    testing.expect(t, !ok)

    players := ecs.query_collect_typed(&world, Player)
    defer delete(players)
    testing.expect_value(t, len(players), 1)
    testing.expect(t, len(players) == 1 && players[0] == player)
}

@(test)
test_wide_queries :: proc(t: ^testing.T) {
    Marker :: struct {}
    Missing :: struct {}
    world: ecs.World
    defer ecs.destroy_world(&world)
    ecs.create_component_pool(&world, Position)
    ecs.create_component_pool(&world, Velocity)
    ecs.create_component_pool(&world, Health)
    ecs.create_component_pool(&world, Mass)
    ecs.create_component_pool(&world, Marker)

    full := ecs.make_entity(&world)
    partial := ecs.make_entity(&world)
    ecs.add(&world, ecs.make_entity(&world), Position{1, 2})
    ecs.add(&world, ecs.make_entity(&world), Velocity{3, 4})
    ecs.add(&world, ecs.make_entity(&world), Mass{5})
    ecs.add(&world, partial, Position{6, 7})
    ecs.add(&world, partial, Health{8, 9})
    ecs.add(&world, partial, Velocity{10, 11})
    ecs.add(&world, full, Position{12, 13})
    ecs.add(&world, full, Health{14, 15})
    ecs.add(&world, full, Velocity{16, 17})
    ecs.add(&world, full, Mass{18})
    ecs.add(&world, full, Marker{})

    three := ecs.query_typed(&world, Position, Velocity, Health)
    id, pos, vel, health, ok := ecs.next_typed(&three)
    testing.expect(t, ok && id == partial && pos^ == Position{6, 7} && vel^ == Velocity{10, 11} && health^ == Health{8, 9})
    id, pos, vel, health, ok = ecs.next_typed(&three)
    testing.expect(t, ok && id == full && pos^ == Position{12, 13} && vel^ == Velocity{16, 17} && health^ == Health{14, 15})
    _, pos, vel, health, ok = ecs.next_typed(&three)
    testing.expect(t, !ok && pos == nil && vel == nil && health == nil)

    four := ecs.query_typed(&world, Mass, Velocity, Position, Health)
    mass: ^Mass
    id, mass, vel, pos, health, ok = ecs.next_typed(&four)
    testing.expect(t, ok && id == full && mass.value == 18 && vel^ == Velocity{16, 17} && pos^ == Position{12, 13} && health^ == Health{14, 15})
    _, mass, vel, pos, health, ok = ecs.next_typed(&four)
    testing.expect(t, !ok && mass == nil && vel == nil && pos == nil && health == nil)

    three_ids := ecs.query_collect_typed(&world, Position, Velocity, Health)
    defer delete(three_ids)
    testing.expect(t, slice.equal(three_ids[:], []ecs.EntityID{partial, full}))
    four_ids := ecs.query_collect_typed(&world, Mass, Velocity, Position, Health)
    defer delete(four_ids)
    testing.expect(t, slice.equal(four_ids[:], []ecs.EntityID{full}))
    missing := ecs.query_collect_typed(&world, Position, Velocity, Health, Missing)
    defer delete(missing)
    testing.expect_value(t, len(missing), 0)

    required := []typeid{Position, Velocity, Health, Mass, Marker}
    legacy := ecs.query(&world, ..required)
    defer ecs.destroy_iterator(legacy)
    id, ok = ecs.next(legacy)
    testing.expect(t, ok && id == full)
    pos, ok = ecs.get_from_query(legacy, id, Position)
    testing.expect(t, ok && pos^ == Position{12, 13})
    _, ok = ecs.next(legacy)
    testing.expect(t, !ok)

    legacy_ids := ecs.query_collect(&world, ..required)
    defer delete(legacy_ids)
    testing.expect(t, slice.equal(legacy_ids[:], four_ids[:]))
}

@(test)
test_add_duplicate_overwrites :: proc(t: ^testing.T) {
    world: ecs.World
    ecs.create_component_pool(&world, Position)

    entity := ecs.make_entity(&world)
    ecs.add(&world, entity, Position{10, 20})
    ecs.add(&world, entity, Position{30, 40})

    // Should have overwritten, not duplicated
    pos, ok := ecs.get(&world, entity, Position)
    testing.expect(t, ok, "Should still have Position")
    testing.expect(t, pos.x == 30 && pos.y == 40, "Position should be overwritten to new value")

    // Dense array should have exactly 1 entry, not 2
    base_pool := world.pools[Position]
    testing.expect_value(t, len(base_pool.owners), 1)

    ecs.destroy_world(&world)
}

@(test)
test_unregistered_component_no_crash :: proc(t: ^testing.T) {
    world: ecs.World
    entity := ecs.make_entity(&world)

    // None of these should crash — Position pool was never created
    testing.expect(t, !ecs.has(&world, entity, Position), "has should return false")

    pos, ok := ecs.get(&world, entity, Position)
    testing.expect(t, !ok, "get should return false")
    testing.expect(t, pos == nil, "get should return nil")

    ecs.remove(&world, entity, Position)  // should be a no-op
    ecs.add(&world, entity, Position{1, 2})  // should be a no-op

    ecs.destroy_world(&world)
}

@(test)
test_add_beyond_max_entities :: proc(t: ^testing.T) {
    world: ecs.World
    ecs.create_component_pool(&world, Position)

    // Manually craft an entity with an out-of-range index
    bad_entity := ecs.make_entity_id(ecs.MAX_ENTITIES + 1, 0)
    ecs.add(&world, bad_entity, Position{99, 99})

    // Should have been rejected
    testing.expect(t, !ecs.has(&world, bad_entity, Position), "Should not have component beyond MAX_ENTITIES")

    ecs.destroy_world(&world)
}

@(test)
test_destroy_entity_swap_and_pop_consistency :: proc(t: ^testing.T) {
    world: ecs.World
    ecs.create_component_pool(&world, Position)

    e1 := ecs.make_entity(&world)
    e2 := ecs.make_entity(&world)
    e3 := ecs.make_entity(&world)
    ecs.add(&world, e1, Position{10, 10})
    ecs.add(&world, e2, Position{20, 20})
    ecs.add(&world, e3, Position{30, 30})

    // Destroy the middle entity — triggers remover + base_remove path
    ecs.destroy_entity(&world, e2)

    // e1 and e3 should still have correct data
    pos1, ok1 := ecs.get(&world, e1, Position)
    testing.expect(t, ok1, "e1 should still have Position")
    testing.expect(t, pos1.x == 10 && pos1.y == 10, "e1 Position should be unchanged")

    pos3, ok3 := ecs.get(&world, e3, Position)
    testing.expect(t, ok3, "e3 should still have Position")
    testing.expect(t, pos3.x == 30 && pos3.y == 30, "e3 Position should be unchanged")

    // Stale reference should fail
    testing.expect(t, !ecs.has(&world, e2, Position), "Destroyed entity should not have Position")

    ecs.destroy_world(&world)
}

@(test)
test_recycled_component_access :: proc(t: ^testing.T) {
    world: ecs.World
    defer ecs.destroy_world(&world)
    ecs.create_component_pool(&world, Position)
    ecs.create_component_pool(&world, Velocity)
    stale := ecs.make_entity(&world)
    ecs.destroy_entity(&world, stale)
    live := ecs.make_entity(&world)
    ecs.add(&world, live, Position{2, 2})

    pos, ok := ecs.get(&world, stale, Position)
    testing.expect(t, !ok && pos == nil)
    testing.expect(t, !ecs.has(&world, stale, Position))
    legacy := ecs.query(&world, Position)
    defer ecs.destroy_iterator(legacy)
    pos, ok = ecs.get_from_query(legacy, stale, Position)
    testing.expect(t, !ok && pos == nil)

    it := ecs.query_typed(&world, Position)
    match, component, matched := ecs.next_typed(&it)
    testing.expect(t, matched && match == live && component != nil && component^ == Position{2, 2})
    _, component, matched = ecs.next_typed(&it)
    testing.expect(t, !matched && component == nil)

    ecs.add(&world, stale, Position{99, 99})
    pos, ok = ecs.get(&world, live, Position)
    testing.expect(t, ok && pos.x == 2)
    ecs.add(&world, stale, Velocity{1, 1})
    testing.expect(t, !ecs.has(&world, live, Velocity))
    ecs.remove(&world, stale, Position)
    testing.expect(t, ecs.has(&world, live, Position))
}

@(test)
test_missing_query_pool :: proc(t: ^testing.T) {
    world: ecs.World
    defer ecs.destroy_world(&world)
    ecs.create_component_pool(&world, Position)
    for _ in 0..<2 {
        ecs.add(&world, ecs.make_entity(&world), Position{})
    }
    it := ecs.query_typed(&world, Position, Velocity)
    _, pos, vel, ok := ecs.next_typed(&it)
    testing.expect(t, !ok && pos == nil && vel == nil)

    reverse := ecs.query_typed(&world, Velocity, Position)
    _, vel, pos, ok = ecs.next_typed(&reverse)
    testing.expect(t, !ok && pos == nil && vel == nil)

    single := ecs.query_typed(&world, Velocity)
    _, vel, ok = ecs.next_typed(&single)
    testing.expect(t, !ok && vel == nil)

    ecs.create_component_pool(&world, Velocity)
    matches := ecs.query_collect_typed(&world, Position, Velocity)
    defer delete(matches)
    testing.expect_value(t, len(matches), 0)
}
