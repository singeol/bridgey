# Transfer measurements

[Raw samples](../website/benchmarks/loopback.csv) · [Generated chart](../website/benchmarks/index.html)

Builds 56, 57 and 68 ran on one arm64 Mac with macOS 27.3. The
Kotlin debug unit-test JVM and a Swift peer compiled with -Onone communicate
over TCP loopback. The fixture has 2,097,152 synthetic bytes with the same
pattern in every run. Each profile runs five times, with a new connection
and fresh keys per round trip. LAN uses the direct framing path, Bluetooth
fragments reads at 509 bytes and waits for every chunk acknowledgement,
and Relay exercises the extended permission and encrypted profile path.
There is no physical radio, internet relay or TLS leg in these numbers.

Android to Mac starts before sending the file offer and ends on the
verified completion acknowledgement. The Swift receiver writes a
temporary file, checks SHA-256, then sends it back. Mac to Android starts
at acceptance of the reverse offer and ends after the JVM checks SHA-256
in memory. The fixture also compares every returned byte. Sender bytes
count application stream writes in the first direction and reads in the
second within those windows, excluding reverse traffic and TCP headers.
Compare each direction against itself. Do not compare the two directions
as if they were identical workloads.

Check out [v0.11.0](https://github.com/singeol/bridgey/tree/v0.11.0) in a separate working directory. Run `./ci/benchmark.sh` on macOS with the Android build prerequisites.
It writes a fresh headerless CSV under `macos/.build/interop/transfer.csv`.
A timeout, missing sample or digest mismatch fails the run. Keep failed
runs separate and investigate before reporting. On 2027-01-02, the build 68 sources ran the same fixture for 30 more samples.
The checked-in dataset
includes a build column and header. The baseline was recorded with this
harness before the binary format and reader change on top of 484260e.
Use `python3 ci/benchmarks.py` to rebuild both charts and
`python3 ci/benchmarks.py --check` to check for drift.

Measurements on physical devices, slow links and multi-gigabyte inputs
are still pending. Record both device models, OS and build numbers,
network conditions, direction, file size, run count, failures and elapsed
time through verified receipt. Keep those data separate from loopback.
