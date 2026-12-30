# DDGR Particle Lab

在 macOS 和 Metal 上验证删除粒子动效的独立预研工程。包含稳定并行筛选、GPU 间接绘制、跨帧资源管理以及四种执行路径的对照实验。

- [对抗性复核与技术答辩依据](particles/REVIEW.md)
- [代码导读和复现步骤](particles/README.md)
- [性能数据与验证范围](submissions/2026/2026-12-30/README.md)
- [四笔技术提交的审计清单](submissions/2026/2026-12-30/manifest.toml)

## 从工作电脑同步

用有权访问该私有仓库的 GitHub 账号执行以下命令。

```sh
git clone https://github.com/danielljc/ddgr-particle-lab.git
cd ddgr-particle-lab
```

任意支持 Git 的平台均可浏览代码。在 Windows、Linux 或 macOS 上，用 Python 3.9 及以上版本运行报告测试。

```sh
python -B particles/tests/report_test.py
```

在支持 Metal 的 Mac 上安装 Apple Command Line Tools 和 Python 3，然后运行完整回放。输出路径须为新目录。

```sh
sh particles/run.sh /tmp/ddgr-review-01 --faults
```

## 审计

独立仓库以初始化提交作为基线，首期四笔技术提交与原预研分支的 particles 源码树逐笔一致。初始化文件和审计工具独立于当期代码统计。使用 Git、Bash 和 jq 复核本地历史时请完整克隆。首期清单固定到 640206d，后续复核改动另见提交历史。

```sh
./tools/submission/verify_manifest.sh submissions/2026/2026-12-30/manifest.toml
```
