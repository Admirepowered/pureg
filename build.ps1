# =====================================================================
# PureG 构建入口（Windows）
#
# 真正的构建逻辑在 tools/win/build.ps1，这里只是转发，
# 保证在仓库根目录可以直接 `pwsh build.ps1`。
#
# Linux / POSIX 用 tools/linux/build.sh
# =====================================================================
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
& (Join-Path $Root "tools/win/build.ps1") @args
exit $LASTEXITCODE