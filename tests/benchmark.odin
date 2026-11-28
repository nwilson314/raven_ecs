package main

import "core:testing"
import "core:time"
import "core:log"
import "core:slice"
import ecs "../src"

// All benchmarks use the same components, frame count, and work per entity.
// Only one variable changes at a time.

BENCH_FRAMES :: 60
BENCH_ENTITIES :: min(100_000, ecs.MAX_ENTITIES)
when ODIN_OPTIMIZATION_MODE <= .Minimal {
	WIDE_BENCH_FRAMES :: 8
	WIDE_BENCH_SAMPLES :: 1
} else {
	WIDE_BENCH_FRAMES :: BENCH_FRAMES
	WIDE_BENCH_SAMPLES :: 7
}

Position :: struct {
	x, y: f32,
}

Velocity :: struct {
	dx, dy: f32,
}

Health :: struct {
	current, max: f32,
}

Mass :: struct {
	value: f32,
}

// Helper: create N entities with Position + Velocity
setup_world_2c :: proc(world: ^ecs.World, n: int) {
	ecs.create_component_pool(world, Position)
	ecs.create_component_pool(world, Velocity)
	for i in 0..<n {
		entity := ecs.make_entity(world)
		ecs.add(world, entity, Position{f32(i), f32(i)})
		ecs.add(world, entity, Velocity{1, 1})
	}
}

run_position_updates :: proc(world: ^ecs.World, frames: int, $use_query_pointers: bool) -> f64 {
	start := time.tick_now()
	for _ in 0..<frames {
		it := ecs.query_typed(world, Position, Velocity)
		for {
			entity, pos, vel, ok := ecs.next_typed(&it)
			if !ok {
				break
			}
			when !use_query_pointers {
				pos, _ = ecs.get(world, entity, Position)
				vel, _ = ecs.get(world, entity, Velocity)
			} else {
				_ = entity
			}
			pos.x += vel.dx * 0.016
			pos.y += vel.dy * 0.016
		}
	}
	duration := time.tick_diff(start, time.tick_now())
	return time.duration_microseconds(duration) / f64(frames) / 1000.0
}

@(test)
bench_query_pointers_vs_get :: proc(t: ^testing.T) {
	query_world: ecs.World
	setup_world_2c(&query_world, BENCH_ENTITIES)
	defer ecs.destroy_world(&query_world)

	get_world: ecs.World
	setup_world_2c(&get_world, BENCH_ENTITIES)
	defer ecs.destroy_world(&get_world)

	query_ms := run_position_updates(&query_world, BENCH_FRAMES, true)
	get_ms := run_position_updates(&get_world, BENCH_FRAMES, false)

	log.infof("[%v entities, 2 components, %v frames]", BENCH_ENTITIES, BENCH_FRAMES)
	log.infof("  query pointers: %.4f ms/frame", query_ms)
	log.infof("  world get:      %.4f ms/frame", get_ms)
	log.infof("  ratio:          %.2fx", get_ms / query_ms)
}

Wide_Query_Path :: enum {
	World_Get,
	Query_Get,
	Typed,
}

run_wide_query :: proc(world: ^ecs.World, $arity: int, $path: Wide_Query_Path) -> f64 {
	start := time.tick_now()
	for _ in 0..<WIDE_BENCH_FRAMES {
		when path == .Typed {
			when arity == 3 {
				it := ecs.query_typed(world, Position, Velocity, Health)
			} else {
				it := ecs.query_typed(world, Position, Velocity, Health, Mass)
			}
		} else {
			when arity == 3 {
				it := ecs.query(world, Position, Velocity, Health)
			} else {
				it := ecs.query(world, Position, Velocity, Health, Mass)
			}
			defer ecs.destroy_iterator(it)
		}

		for {
			when path == .Typed {
				when arity == 3 {
					_, pos, vel, health, ok := ecs.next_typed(&it)
				} else {
					_, pos, vel, health, mass, ok := ecs.next_typed(&it)
				}
			} else {
				entity, ok := ecs.next(it)
			}
			if !ok {
				break
			}

			when path == .World_Get {
				pos, _ := ecs.get(world, entity, Position)
				vel, _ := ecs.get(world, entity, Velocity)
				health, _ := ecs.get(world, entity, Health)
				when arity == 4 {
					mass, _ := ecs.get(world, entity, Mass)
				}
			} else when path == .Query_Get {
				pos, _ := ecs.get_from_query(it, entity, Position)
				vel, _ := ecs.get_from_query(it, entity, Velocity)
				health, _ := ecs.get_from_query(it, entity, Health)
				when arity == 4 {
					mass, _ := ecs.get_from_query(it, entity, Mass)
				}
			}

			scale := health.current
			when arity == 4 {
				scale *= mass.value
			}
			pos.x += vel.dx * scale
			pos.y += vel.dy * scale
		}
	}
	return f64(time.duration_nanoseconds(time.tick_diff(start, time.tick_now()))) / f64(WIDE_BENCH_FRAMES) / 1_000_000
}

bench_wide_queries :: proc(t: ^testing.T, $arity: int) {
	world: ecs.World
	defer ecs.destroy_world(&world)
	ecs.create_component_pool(&world, Position)
	ecs.create_component_pool(&world, Velocity)
	ecs.create_component_pool(&world, Health)
	when arity == 4 {
		ecs.create_component_pool(&world, Mass)
	}
	for i in 0..<BENCH_ENTITIES {
		entity := ecs.make_entity(&world)
		ecs.add(&world, entity, Position{f32(i), f32(i)})
		ecs.add(&world, entity, Velocity{1, 1})
		ecs.add(&world, entity, Health{2, 2})
		when arity == 4 {
			ecs.add(&world, entity, Mass{3})
		}
	}

	paths := [?]Wide_Query_Path{.World_Get, .Query_Get, .Typed}
	times: [Wide_Query_Path][WIDE_BENCH_SAMPLES]f64
	// Warm up once, then rotate execution order between timed samples.
	for sample in 0..=WIDE_BENCH_SAMPLES {
		for i in 0..<len(paths) {
			path := paths[(i + sample) % len(paths)]
			elapsed: f64
			switch path {
			case .World_Get: elapsed = run_wide_query(&world, arity, .World_Get)
			case .Query_Get: elapsed = run_wide_query(&world, arity, .Query_Get)
			case .Typed: elapsed = run_wide_query(&world, arity, .Typed)
			}
			if sample > 0 {
				times[path][sample - 1] = elapsed
			}
		}
	}

	expected := f32((WIDE_BENCH_SAMPLES + 1) * len(paths) * WIDE_BENCH_FRAMES * (2 if arity == 3 else 6))
	positions := ecs.query_typed(&world, Position)
	for i in 0..<BENCH_ENTITIES {
		_, pos, ok := ecs.next_typed(&positions)
		if !testing.expect(t, ok && pos.x == f32(i) + expected && pos.y == f32(i) + expected) {
			break
		}
	}

	log.infof("[%v entities, %v components, %v samples of %v frames]", BENCH_ENTITIES, arity, WIDE_BENCH_SAMPLES, WIDE_BENCH_FRAMES)
	for path in paths {
		slice.sort(times[path][:])
		log.infof("  %v: %.4f ms/frame median", path, times[path][WIDE_BENCH_SAMPLES / 2])
	}
}

@(test)
bench_three_component_queries :: proc(t: ^testing.T) {
	bench_wide_queries(t, 3)
}

@(test)
bench_four_component_queries :: proc(t: ^testing.T) {
	bench_wide_queries(t, 4)
}

@(test)
bench_typed_query_scaling :: proc(t: ^testing.T) {
	sizes := [?]int{max(1, BENCH_ENTITIES / 10), max(1, BENCH_ENTITIES / 2), BENCH_ENTITIES}

	log.infof("[typed query scaling, 2 components, %v frames]", BENCH_FRAMES)
	for n in sizes {
		world: ecs.World
		setup_world_2c(&world, n)
		ms := run_position_updates(&world, BENCH_FRAMES, true)
		log.infof("  %v entities: %.4f ms/frame (%.0f entities/ms)", n, ms, f64(n) / ms)
		ecs.destroy_world(&world)
	}
}

// --- Benchmark 3: Pure iteration (no component access) ---

@(test)
bench_pure_iteration :: proc(t: ^testing.T) {
	N :: BENCH_ENTITIES

	world: ecs.World
	setup_world_2c(&world, N)
	defer ecs.destroy_world(&world)

	count := 0
	start := time.tick_now()
	for _ in 0..<BENCH_FRAMES {
		it := ecs.query_typed(&world, Position, Velocity)
		for {
			_, _, _, ok := ecs.next_typed(&it)
			if !ok {
				break
			}
			count += 1
		}
	}
	duration := time.tick_diff(start, time.tick_now())
	avg_ms := time.duration_microseconds(duration) / f64(BENCH_FRAMES) / 1000.0

	log.infof("[pure iteration, %v entities, 2 components, %v frames]", N, BENCH_FRAMES)
	log.infof("  %.4f ms/frame (%v entities visited)", avg_ms, count)
}

// --- Benchmark 4: Add/remove throughput ---

@(test)
bench_add_remove :: proc(t: ^testing.T) {
	N :: BENCH_ENTITIES

	world: ecs.World
	ecs.create_component_pool(&world, Position)
	ecs.create_component_pool(&world, Velocity)
	defer ecs.destroy_world(&world)

	entities := make([dynamic]ecs.EntityID, N)
	defer delete(entities)
	for i in 0..<N {
		entities[i] = ecs.make_entity(&world)
	}

	start := time.tick_now()

	for entity in entities {
		ecs.add(&world, entity, Position{1, 1})
		ecs.add(&world, entity, Velocity{1, 1})
	}
	for entity in entities {
		ecs.remove(&world, entity, Position)
		ecs.remove(&world, entity, Velocity)
	}

	duration := time.tick_diff(start, time.tick_now())
	total_ms := time.duration_microseconds(duration) / 1000.0

	log.infof("[add+remove, %v entities, 2 components]", N)
	log.infof("  total: %.4f ms", total_ms)
	log.infof("  per entity (add+remove both): %.4f µs", total_ms * 1000.0 / f64(N))
}
