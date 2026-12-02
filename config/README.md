# Configuration Reference (`config/antigravity-multi.json`)

> **简体中文**：推荐直接双击根目录的 `Open-Settings.bat` 进行可视化修改；也可以手动编辑本目录下的 `antigravity-multi.json`，保存后下次启动立即生效。  
> **Русский**: Рекомендуется редактировать настройки через `Open-Settings.bat`; ручные правки `antigravity-multi.json` применяются сразу при следующем запуске.  
> **English**: Recommended to edit visually via `Open-Settings.bat`; manual edits to `antigravity-multi.json` take effect immediately on the next launch.

## Common Examples / 常用示例 / Примеры

- **Primary + 1 isolated account (default / 默认 / по умолчанию)**:
  `"launchPrimary": true, "secondaryCount": 1`
- **Primary + 3 isolated accounts (4 windows total)**:
  `"launchPrimary": true, "secondaryCount": 3`
- **Only 2 isolated accounts (skip primary)**:
  `"launchPrimary": false, "secondaryCount": 2`
- **Custom proxied app (strict proxy mode)**:
  `"launchMode": "proxy", "customProxyLauncherPath": "C:\\Path\\To\\Antigravity (Proxy).lnk"`
- **Standard Antigravity directly (no proxy warnings)**:
  `"launchMode": "standard", "customExePath": ""`
- **Named profiles**:
  `"secondaryProfiles": ["Work", "Personal"], "secondaryCount": 2`
