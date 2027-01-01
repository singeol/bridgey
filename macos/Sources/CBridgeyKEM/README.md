# ML-KEM on macOS

The portable C sources under upstream/mlkem come from
[mlkem-native v2.1.0](https://github.com/pq-code-package/mlkem-native/tree/4d69d6b0358e678e3a694ea1bb8404a41770f68e/mlkem).
Use the MIT option in upstream/LICENSE. The application bundles the license.
To reproduce the import from a clean checkout of that commit, copy LICENSE
and all .h, .c and .inc files under mlkem with their relative paths, skipping
directories named native. Do not copy test randomness or assembly backends.

SwiftPM and the loopback runner compile only BridgeyKEM.c. It includes the
upstream single compilation unit for ML-KEM-768. Security.framework supplies
randomness for each key generation and encapsulation. The Swift wrapper
checks exact lengths before passing buffers to C. Android uses the lightweight
Bouncy Castle implementation without changing system providers.
