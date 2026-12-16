# Windows 共享版安装包图标与签名说明

## 当前安装包

- 文件：`dist\WeKnora-Shared-Setup-v0.9.1.exe`
- SHA256：`9daf4b942a7ec98cb7bd668374c6ba0df236882901488e55f019657222de508b`
- 图标：使用 WeKnora 官方桌面应用图标
  （`cmd/desktop/build/appicon.png` 生成的多尺寸 `weknora.ico`）；
  安装程序、开始菜单快捷方式和卸载项都使用该图标。
- 签名：**自签名（Self-Signed）Authenticode 签名**，不是公共 CA 证书。

签名证书：

| 项 | 值 |
|---|---|
| Subject | `CN=WeKnora Shared Self-Signed` |
| Thumbprint | `0950897BA80EF7F9FD30DFE901514F65BFCE3342` |
| 公钥文件 | `dist\WeKnora-Shared-CodeSigning.cer` |
| 算法 | SHA-256 / RSA 2048 |
| 有效期 | 约 5 年 |

## 为什么状态不是“受信任”

签名已经嵌入安装包，但这台机器或目标机没有把该自签名证书放入受信任根之前，
Windows 会显示“未知发布者”；用 PowerShell 检查时状态会是 `UnknownError`
（证书链在不受信任的根终止）。这是自签名证书的预期行为，不代表安装包没有签名。

如果目标机需要减少 SmartScreen/UAC 的未知发布者提示，需要管理员把公钥证书
导入“受信任的根证书颁发机构”，建议同时导入“受信任的发布者”：

```powershell
Import-Certificate -FilePath .\WeKnora-Shared-CodeSigning.cer -CertStoreLocation Cert:\LocalMachine\Root
Import-Certificate -FilePath .\WeKnora-Shared-CodeSigning.cer -CertStoreLocation Cert:\LocalMachine\TrustedPublisher
```

导入后可用：

```powershell
Get-AuthenticodeSignature .\WeKnora-Shared-Setup-v0.9.1.exe |
  Select-Object Status, @{n='Publisher';e={$_.SignerCertificate.Subject}}
```

这也只解决本机（或通过组策略分发到内网机器）的信任问题。对公网分发或希望
完全消除提示，应使用单位购买的公共可信代码签名证书（OV/EV），并最好带 RFC3161
时间戳。

## 换成单位证书重新签名

构建脚本 `build\sign-windows-installer.ps1` 支持 PFX 或已安装的证书指纹。
拿到单位证书后，不需要重新打 3 GB 包，只需对成品重新签名：

```powershell
powershell -ExecutionPolicy Bypass -File .\build\sign-windows-installer.ps1 `
  -Exe .\dist\WeKnora-Shared-Setup-v0.9.1.exe `
  -PfxPath D:\secure\codesign.pfx -PfxPassword '<password>' `
  -TimestampServer http://timestamp.digicert.com
```

如果已有证书在当前用户的个人证书存储中，可用 `-Thumbprint <SHA1>`。
签名脚本会更新同名的 `.sha256` 文件。

注意：

- 当前自签名证书的私钥只保存在这台构建机的当前用户证书存储中，没有导出成
  `.pfx`，也没有写进安装包；如以后要在另一台机器上继续用同一自签名身份签名，
  需要先导出 PFX 并把私钥当作机密保管。
- 签名只覆盖外层安装程序；Inno Setup 内部的卸载程序 `unins000.exe` 没有单独签名。
  如需对卸载程序也签名，需要使用 `signtool` + Inno Setup 的签名选项，并重新编译。
- 当前安装包未带时间戳；如果证书过期，已有签名的长期有效性会受影响。
