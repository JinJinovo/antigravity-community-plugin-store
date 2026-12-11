@echo off
chcp 65001 >nul
echo ====================================================
echo   Antigravity 社区插件市场 - 一键安装脚本
echo   Community Plugin Store - One-Click Installer
echo ====================================================
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0build.ps1"
if %errorlevel% equ 0 (
  echo.
  echo [成功] 已安装完成！请重启或打开 Antigravity，在左侧边栏或右侧辅助栏 "+" 中打开「社区插件市场」。
  echo [Success] Installed! Restart or open Antigravity and launch "Community Plugin Store" from the sidebar.
) else (
  echo.
  echo [失败] 安装过程中出现错误，请检查上方输出信息。
)
echo.
pause
