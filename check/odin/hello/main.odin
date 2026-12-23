package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:thread"

main :: proc() {
	worker := thread.create_and_start(proc() {fmt.println("root", int(math.sqrt(f64(81))))})

	thread.join(worker)
	thread.destroy(worker)
	fmt.println("arguments", len(os.args) - 1)
}
