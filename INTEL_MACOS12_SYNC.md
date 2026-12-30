# Intel Mac / macOS 12 分支同步说明

本仓库是 `ldjx7/multi-agent-account-manager` 的 Fork，专门适配 **Intel Mac + macOS 12.7**。

## 日常使用

- 已安装应用：`/Applications/叠号.app`（社区版，纯开源构建，无官方前端热更新）。
- 检查新版本：应用内「检查更新」（更新源已指向 `navhu/multi-agent-account-manager`）。

## 同步上游新版本并自动发布 Intel 安装包

在本机终端执行（不需要安装 Rust）：

```bash
cd ~/Developer/multi-agent-account-manager
./scripts/sync-upstream.sh
```

脚本会自动完成：
1. 拉取上游 `main` 并 `git merge`（合并前自动打本地备份标签 `backup/pre-sync-*`）。
2. 重新应用 macOS 12 适配补丁：
   - `minimumSystemVersion` 强制为 `12.0`
   - `manager.json` 保留 `notification:default` 权限
   - `updater.rs` 更新地址保持指向 `navhu`
   - `proxy_geo.ts` 中的 `(?<![a-zA-Z])` 自动替换为 `(^|[^a-zA-Z])`
3. 本地运行 `npm run build` 并用 macOS 12 的 `jsc` 做语法和后行断言预检，不合格直接中止、不会推送。
4. 推送 `main` 并打标签 `v<版本号>-community` 推送到 GitHub，触发 `.github/workflows/intel-macos12.yml` 云端编译 Intel x86_64 DMG 并发布到 Releases。
5. 云端构建约 20 分钟。完成后应用内「检查更新」即可直接升级。

### 遇到合并冲突怎么办

脚本遇到冲突会自动停下并列出冲突文件。你只需：

1. 让 AI（如 Grok）打开这些文件帮你解决冲突并 `git add -A && git commit`，保留适配相关项。
2. 再运行一次 `./scripts/sync-upstream.sh --resume`。

### 其他参数

- `./scripts/sync-upstream.sh --dry-run`：只在本地合并、打补丁、预检，不推送也不触发构建（用于测试上游更新）。
- `./scripts/sync-upstream.sh --release-only`：不同步上游，直接用当前本地代码发一个新包。
- `./scripts/sync-upstream.sh --tag v0.9.20-community`：指定自定义 Release 标签。
