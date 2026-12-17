struct Point {
    x: i32,
    y: i32,
}

struct Record {
    origin: Point,
    weight: i32,
}

#[inline(never)]
fn calculate(seed: i32) -> i32 {
    let record = Record {
        origin: Point { x: seed, y: 3 },
        weight: 2,
    };
    let mut total = record.origin.x;
    let mut delta = record.weight;
    total += delta; // BREAK HERE
    delta += 1; // STEP 01
    total += delta; // STEP 02
    total += 3; // STEP 03
    total += 4; // STEP 04
    total += 5; // STEP 05
    total += 6; // STEP 06
    total += 7; // STEP 07
    total += 8; // STEP 08
    total += 9; // STEP 09
    total += 10; // STEP 10
    total += 11; // STEP 11
    total += 12; // STEP 12
    total += 13; // STEP 13
    total += 14; // STEP 14
    total += 15; // STEP 15
    total += 16; // STEP 16
    total + record.origin.y // FINISH HERE
}

#[inline(never)]
fn report(seed: i32) {
    let result = calculate(seed);
    println!("rdbg result: {result}");
}

fn main() {
    println!("rdbg start");
    report(40);
}
