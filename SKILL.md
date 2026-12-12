---
name: codex-control-tower
description: 在 Windows 本地初始化或只读检查 Codex 控制塔 V2.1 项目脚手架。用户说“安装 Codex控制塔”“安装控制塔”“搭建控制塔”或要求检查本地控制塔安装状态时使用。仅处理项目五件套、调度索引和模型路由。
---

# Codex 控制塔安装器

1. 确定用户指定的项目目录，赋给 `$targetPath`（绝对路径）。目标不明确时先问目录。不要默认写入 Skill 包目录。
2. 以本 SKILL.md 所在目录为基准定位脚本。在该目录下按下例运行，在其他目录使用脚本绝对路径。仅检查时加 `-AuditOnly`，不要自动安装或修复。

```powershell
& .\scripts\Install-ControlTower.ps1 -TargetPath $targetPath
```

3. 读取 JSON，报告版本、目标、契约版本、审计结果及新建和复用情况。仅在退出码为 0 且 `audit_passed=true` 时报告本地检查通过。
4. 审计未通过时列出 `missing` 与 `conflicts`。安装冲突时报告备份位置（如有）并停止。失败时说明错误、回滚情况和 `rollback_incomplete`，先核对保留项。中断后先只读检查，确认无冲突再按原安装请求补缺。

保留已有非空项目文档，不覆盖冲突文件。不要调用内部调度台、模拟侧栏注册、修改隐藏配置或操作账号、密钥、付款、知识库及聊天记录。安装结果仅为本地脚手架，`dispatch_ready=false`，`registration_required=true`。
