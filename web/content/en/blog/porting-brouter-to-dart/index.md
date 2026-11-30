---
title: Porting BRouter to Dart, and proving it routes the same
description: How Velorki runs the BRouter bike router on iOS, Android and in the browser, ported from Java to Dart, with 224 recorded routes that prove it routes the same.
date: 2026-11-14
updated: 2026-11-30
author: steffen
category: engineering
image: cover.png
imageAlt: 'Diagram: BRouter 1.7.10 in Java and the Dart port both route the same 224 recorded requests, compared at three levels: tile decoding byte-identical, profile evaluation bit-identical, and routes as GeoJSON byte for byte.'
---

Velorki computes bike routes on the phone, without a server. The router is my port of [BRouter](https://github.com/abrensch/brouter) from Java to Dart. BRouter is the open-source router behind many OpenStreetMap bike apps. It is a Java program, and Java does not run on an iPhone, so the port is also how BRouter's routing gets onto iOS. In this post I describe how I did the port and how I check that it gives the same answers as the original.

## Why port it at all

A route planner that needs a signal is not much use in the mountains, or abroad without roaming. So the routing had to run on the device. BRouter was my first choice for the engine. Its profiles for trekking, road, gravel and mountain bikes have years of tuning behind them, and one of its `.rd5` tiles holds everything the router needs for a 5 × 5 degree area in a few dozen megabytes.

BRouter is written in Java. That runs on Android but not on iOS, and Velorki is a Flutter app that needs the same router on both, and later in the browser as well. I saw three ways to get there.

I could have run BRouter on a server. That needs a connection, costs money for every request, and every route a rider plans would pass through my server, which I wanted to avoid. Writing my own router would have taken years to get anywhere near BRouter's profiles. Porting BRouter to Dart gave me one code base for iOS, Android and the web, and the profiles keep working unchanged. I went with the port.

## A transliteration, on purpose

The port is mechanical by design. Each Java class has its own Dart file with the same name, the methods come in the same order, and even upstream's typos are still there. I don't change anything inside a ported file. Whatever is specific to Velorki lives in wrappers around them.

I do this because it keeps the port maintainable. When BRouter releases a new version, its Java diff maps onto the Dart files one to one. I look up the changed class in the mapping table and make the same change in the same method. Once a ported file starts to drift from the original, that stops working.

The port is about 23,700 lines of Dart in 106 files and covers BRouter's `util`, `codec`, `mapaccess`, `expressions` and `core` modules.

## Making Dart behave like the JVM

The algorithms were straightforward to port. Most of the work went into the many small ways Java and Dart treat numbers differently. In a router those differences decide which of two nearly equal paths wins.

Integers were the first. Dart's `int` has 64 bits, while Java's `int` overflows at 32, and BRouter's hashing, CRCs and bit coders depend on that overflow. The port wraps values explicitly wherever they can overflow or get shifted, and masks shift distances the way the JVM does.

BRouter hashes float arrays with the JDK's `Arrays.hashCode`, so the port needs that too. This is the JDK's line:

```java
result = 31 * result + Float.floatToIntBits(element);
```

And this is the same line in the port, where `i32` cuts the result back to 32 bits:

```dart
result = i32(31 * result + floatToIntBits(a[i]));
```

Floats came next. BRouter does its cost arithmetic in 32-bit `float`, a type Dart doesn't have. Every float operation in the port rounds through a `Float32List`, which happens 57 times per way section in the hottest function.

Then the smaller cases. Dart's `%` never returns a negative number, while Java's takes the sign of the dividend. Java's `(int)` cast of a double saturates and turns NaN into 0. `Math.round(0.49999999999999994)` is 0 in Java. Each of these got its own helper.

These are a few of them, as they are in the port's `jvm.dart`:

```dart
/// `(int) v` for an integral value: wrap to a Java `int`.
int i32(int v) => v.toSigned(32);

/// Java `int` `v >>> n` (the JVM masks the distance with `& 31`).
int ushr32(int v, int n) => ((v & 0xffffffff) >> (n & 31)).toSigned(32);

/// Java `%` on integers: the remainder takes the sign of the dividend.
int rem(int a, int b) => a.remainder(b);

final Float32List _f32 = Float32List(1);

/// Java `float` round trip: `(double) (float) v`.
double f32(double v) {
  _f32[0] = v;
  return _f32[0];
}

/// Java `(int) d` for a double: NaN gives 0, out-of-range saturates.
int d2i(double d) {
  if (d >= 2147483647.0) return intMaxValue;
  if (d <= -2147483648.0) return intMinValue;
  if (d.isNaN) return 0;
  return d.truncate();
}
```

One part of the search walks a `java.util.HashMap`, and how many nodes it creates depends on the order of that walk. So the port has a small hash map with Java's bucket order and resize behaviour.

Sine and cosine took the longest. On HotSpot, `Math.sin` and `Math.cos` are compiled to Intel's math library, which doesn't agree bit for bit with Java's own reference implementation or with the C library the Dart VM uses. In BRouter's table of 1,800 precomputed distance factors, 60 came out different. I transcribed the main path of the JVM's version and checked it against 2,000,000 values sampled from the JVM, all bit-identical. `Math.exp` got the same treatment.

## The oracle

For a router, matching most of the time isn't enough, because a difference of one bit in a cost can flip a route. The repository therefore has an oracle. It runs the real BRouter 1.7.10 against two committed tiles, Madeira and the area around Reykjavík, and records every result.

The port is held to it at three levels:

| Level | What has to match |
|---|---|
| L1 | Byte-identical encoding and decoding of the tile format, including two real micro-caches from the tiles |
| L2 | Bit-identical evaluation of the routing profiles over a corpus of real way tags |
| L3 | 224 routing requests (point to point, via points, avoided areas, round trips, voice hints) across six profiles, with the produced GeoJSON compared byte for byte |

The first complete run of the routing core matched all 200 cases the corpus had at the time, down to each coordinate, message row and travel time.

Recording the corpus also turned up a few oddities in BRouter itself. Some encoder calls, for example, never finish for `Integer.MAX_VALUE`. Those values don't occur in real tile data, and the port reproduces the behaviour anyway, because parity comes first.

## How fast is it

On my laptop the port runs at about half the speed of a warmed-up JVM. A 67 km trekking route across Madeira takes 0.74 seconds when compiled ahead of time, which is how the release app runs. A later performance pass made long routes 10 to 20 % faster, and I only kept a change if every corpus case stayed identical. Memory peaks at about 76 MB for the whole run, including the worker isolate the app routes in.

![Bar chart of routing times on a laptop: a 3.6 km route takes 72 ms in the Dart port and 33 ms on the JVM, a 5.9 km route with an avoided area 74 ms and 37 ms, a 9.9 km round trip 410 ms and 204 ms.](speed.png)

## Making it faster

Half the speed of the JVM is fine for a 10 km ride, but on a slow phone a long route or a loop search takes a while. So I went back to it in November, this time on an arm64 Mac, where the 67 km Madeira route took 570 ms against 276 ms on the JVM.

The first lesson was to profile the code the phone actually runs. My earlier profiles came from the Dart VM's JIT, and they pointed at the float emulation as the main cost. Compiled ahead of time and sampled with macOS's `sample`, the float rounding turned out to be 3 to 4 % of the time. The real costs were in places I had not looked at:

- The ahead-of-time compiler did not inline small helpers such as `i32` or the bit decoder's `decodeBit` into the large cost and decoding functions, so every one of them was a real call. Marking them with `@pragma('vm:prefer-inline')` took 12 % off.
- `int.toDouble()` compiled to a call that boxes the integer and allocates the result on the heap, 20 times per way section. Writing `v + 0.0` instead compiles to a single instruction and gives the same value. That was another 5 %.
- The `Float32List` round trip from the code above goes through memory. Putting the value in a SIMD lane, `Float32x4.splat(v).x`, rounds it the same way and stays in registers. The web build keeps the list, because there a `Float32x4` is an object of its own. A test holds the two to the same bits over three million values.
- The search's priority queue stored its entries in a typed list, and every store checked the type again. An untyped list with a cast on the way out took 3 % off.

Together that made routes 18 to 23 % faster, and the Madeira route came down to about 440 ms. As before, a change only stayed when all 224 recorded routes came out byte for byte the same.

The second idea was about work the router repeats. BRouter computes a route in several passes, and each pass builds its own graph of the road network, decoding every map cell it needs from the tile's compressed format. A cell that two passes need gets decoded twice. On my test routes in the Java original, decoding took about a third of the routing time, and 36 to 44 % of the decoded bytes were such repeats.

I wanted this one in BRouter itself rather than only in my port, so I built it in Java first. The decoder wrote down what it decoded, and the next pass built the cell from that record without touching the bit stream again. On my test routes on Madeira and Iceland that made the Java router 6 to 17 % faster and the Dart port up to 13 %, with identical output on all 224 requests, and I opened [pull request #1015](https://github.com/abrensch/brouter/pull/1015) upstream.

BRouter's author, Arndt Brenschede, was not convinced. He pointed out that I had looked at speed and ignored memory, and that capping the records limits what they can gain. So I measured what I should have measured before: longer routes, a dense city, and the smallest heap each route completes in.

He was right. From about 100 km up to a 1,209 km leg from Hamburg to Milan, the change gained nothing and needed 7 to 9 MB more memory, 10 to 18 MB in the Dart port. Long routes repeat a smaller share of their decoding, 12 to 33 % of the bytes, and the records are capped. Short routes through Manhattan gained nothing in Dart either, most likely because a dense city fills the cap within a few kilometres. What was left was a gain on short routes in sparse places, which are fast already. I closed the pull request and took the change out of the port again.

My test routes were the wrong ones. Two small islands made a narrow gain look general, and the routes that actually feel slow, in cities and over long distances, were not among them.

| 67 km Madeira route, arm64 Mac | Time |
|---|---:|
| JVM, BRouter 1.7.10 | 276 ms |
| Dart port, compiled ahead of time, before | 570 ms |
| Dart port, after | about 440 ms |

The port is now about 1.6 times slower than a warmed-up JVM instead of 2.1 times.

## The same engine in the browser

The web planner at [app.velorki.com](https://app.velorki.com) runs the same router, compiled to WebAssembly. This works because Dart's `int` has 64 bits in WebAssembly, as it does on the phone. When I compiled it to plain JavaScript, where integers are doubles, it produced wrong routes, so the web build is WebAssembly only.

## Keeping up with upstream

Once a week a job checks for a new BRouter release, replays the corpus against it and opens an issue with any differences. It never moves the pinned version on its own. To move it, I port the release as a patch, record the corpus again and get every case passing.

## Thanks

All of the routing knowledge in Velorki comes from BRouter, by Arndt Brenschede and its contributors. The port is in [`app/packages/brouter_dart`](https://github.com/orkitec/velorki/tree/main/app/packages/brouter_dart), with a README that maps every Java class to its Dart file. The oracle is in [`tools/brouter-oracle`](https://github.com/orkitec/velorki/tree/main/tools/brouter-oracle).
