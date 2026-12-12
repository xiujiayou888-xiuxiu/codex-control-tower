# Codex 控制塔 Skill

面向 Windows PowerShell 5.1 或 PowerShell 7。保留包内 `SKILL.md`、`agents/openai.yaml`、`skill.json`、`assets/` 和 `scripts/` 的相对位置。脚本从清单读取版本，从模板读取本地 V2.1 配置。

## 使用

在包根目录打开 PowerShell，将示例路径换成目标项目的绝对路径。只检查时仅执行第二条命令。

```powershell
& .\scripts\Install-ControlTower.ps1 -TargetPath 'D:\Projects\Example'
& .\scripts\Install-ControlTower.ps1 -TargetPath 'D:\Projects\Example' -AuditOnly
```

- 安装补齐缺失的 `AGENTS.md`、`PROJECT.md`、`STATUS.md`、`DECISIONS.md`、`NEXT.md`。已有非空文档原样保留，不校验其业务内容。
- `control-tower/` 下的 `dispatch-index.json` 和 `model-routing.json` 必须与模板匹配。允许对象键顺序和排版不同，拒绝重复键、类型变化或实际配置差异。
- 只读审计不创建目录、备份或修复。退出码 0 且 JSON 中 `audit_passed=true` 表示本地检查通过。退出码 2 表示缺项或冲突，1 表示执行失败。

## 恢复

安装遇到空白文档或配置冲突时，先将冲突文件复制到目标的 `control-tower-backups/conflict-<唯一标识>/` 再停止。路径类型冲突不移动目录。先核对原件和备份，不要直接删除或覆盖原件。

脚本先在同目录写临时文件，再以不覆盖方式改名。写入失败时仅尝试撤回本次新建且未变化的文件和本次创建的空目录。检查 `rollback_incomplete` 中的保留项。中断后先执行只读审计，无冲突时重新安装补缺。旧的 `.ct-*.tmp` 不自动清理。

## 验证和边界

在源码根目录运行 `& .\tests\Install-ControlTower.Tests.ps1`。测试使用独立临时目录，并调用本机可用的 PowerShell 进程核对重装结果。

本地索引不注册项目、不创建侧栏项、不执行派发、不占用执行槽，也不更改隐藏宿主设置。脚手架保持 `dispatch_ready=false` 和 `registration_required=true`。宿主接入须另走公开接口。
