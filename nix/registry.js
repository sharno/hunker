// Elm's binary registry is an ordered map keyed by (author, project).
// Only the locked version is needed, so each list of older versions is empty.
const packages = Object.entries(JSON.parse(process.env.versions)).sort(
  ([left], [right]) =>
    Buffer.compare(
      Buffer.from(left.replace("/", "\0")),
      Buffer.from(right.replace("/", "\0")),
    ),
);
const count = Buffer.alloc(8);
count.writeBigUInt64BE(BigInt(packages.length));
const entries = packages.flatMap(([name, version]) => [
  ...name
    .split("/")
    .flatMap((part) => [Buffer.from([part.length]), Buffer.from(part)]),
  Buffer.from(version.split(".").map(Number)),
  Buffer.alloc(8),
]);
process.stdout.write(Buffer.concat([count, count, ...entries]));
