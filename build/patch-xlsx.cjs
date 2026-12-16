// 将上游前端的 xlsx 依赖固定到 npm 镜像可用的 0.18.5。
//
// 上游 v0.9.1 依赖 xlsx 0.20.2，而它只发布在 cdn.sheetjs.com；本构建网络
// 访问很慢。若 npm ci 卡在下载 xlsx，可在构建前执行：
//
//   node build\patch-xlsx.cjs D:\src\WeKnora\frontend
//
// 注意：0.18.5 比 0.20.2 旧，存在已知安全问题，网络允许时应改回新版本。
// 本脚本会直接改写该目录下的 package.json 与 package-lock.json。
const fs = require("fs");
const path = require("path");

const dir = process.argv[2];
if (!dir) {
  console.error("usage: node build\\patch-xlsx.cjs <WeKnora frontend dir>");
  process.exit(1);
}
const lockPath = path.join(dir, "package-lock.json");
const pkgPath = path.join(dir, "package.json");
if (!fs.existsSync(lockPath) || !fs.existsSync(pkgPath)) {
  console.error(`找不到 package.json / package-lock.json: ${dir}`);
  process.exit(1);
}

// npm 镜像上 0.18.5 的 tarball 完整性校验值（与官方 tarball 一致）
const integrity = "sha512-dmg3LCjBPHZnQp5/F/+nnTa+miPJxUXB6vtk42YjBBKayDNagxGEeIdWApkYPOf3Z3pm3k62Knjzp7lMeTEtFQ==";

const readJson = (p) => JSON.parse(fs.readFileSync(p, "utf8").replace(/^\uFEFF/, ""));

const lock = readJson(lockPath);
if (!lock.packages || !lock.packages["node_modules/xlsx"]) {
  console.error("package-lock.json 里没有 node_modules/xlsx 条目，跳过以免破坏 lock");
  process.exit(1);
}
lock.packages["node_modules/xlsx"] = {
  version: "0.18.5",
  resolved: "https://registry.npmmirror.com/xlsx/-/xlsx-0.18.5.tgz",
  integrity,
  dependencies: {
    "adler-32": "~1.3.0",
    cfb: "~1.2.1",
    codepage: "~1.15.0",
    "crc-32": "~1.2.1",
    ssf: "~0.11.2",
    wmf: "~1.0.1",
    word: "~0.3.0",
  },
  bin: { xlsx: "bin/xlsx.njs" },
  license: "Apache-2.0",
};
if (lock.packages[""].dependencies && lock.packages[""].dependencies.xlsx) {
  lock.packages[""].dependencies.xlsx = "0.18.5";
}
fs.writeFileSync(lockPath, JSON.stringify(lock, null, 2));

const pkg = readJson(pkgPath);
if (!pkg.dependencies || !pkg.dependencies.xlsx) {
  console.error("package.json 里没有 xlsx 依赖");
  process.exit(1);
}
pkg.dependencies.xlsx = "0.18.5";
fs.writeFileSync(pkgPath, JSON.stringify(pkg, null, 2));
console.log(`patched xlsx -> 0.18.5 in ${dir}`);
