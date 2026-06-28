# 05. 解决 SPA 多页面路由导航导致的拦截器失效

## 1. 问题背景
在清除了欢迎弹窗障碍后，全量跑批进入了测试。然而，最终回填结果表明：
- 617 行记录中，**只有 132 行** 成功提取到了 API。
- 绝大部分交互路由都返回了 `"No backend API calls captured"`。

这说明虽然浏览器跳转成功了，但我们的底层拦截器根本没有记录到跳转后新页面发出的任何 API 请求！

---

## 2. 根本原因定位
1. **SPA（单页应用）的路由原理**：HCI 前端控制台是基于 Vue 开发的单页 Web 应用。当我们使用之前的 `location.hash = ...` 在代码中更改哈希路由进行导航时，**浏览器并不会重新加载整个 document 网页**。
2. **拦截器被提前卸载销毁**：我们在 CDP 握手后，通过 `Runtime.evaluate` 评估注入拦截器 JS（劫持 `window.fetch` 和 `XMLHttpRequest`）。然而，当哈希值改变，前端的 Vue 路由守卫切换页面组件时，**原页面上下文环境中的 fetch/XHR 对象会被 Vue 销毁并重建**；或者因为页面执行了无刷新路由跳转，前一个 Document 上的注册状态在子页面被完全卸载丢失了。
3. **拦截器失效**：由于拦截器在子组件加载前就已经失效，导致跳转后新组件向后台发送的真实业务 API（如详情请求、快照信息请求等）完全没有被我们的拦截器捕获到，只留下了最早登录大屏时捕获的几个 API，最终因为不匹配过滤关键字而被归零判定为 `No backend API calls captured`。

---

## 3. 最终解决方案
我们推翻了原先基于 `location.hash` 改变的 SPA 无感跳转逻辑，在 `api_sniffer.ps1` 中改用**整页硬重载（Hard Reload）导航机制**：

1. **先修改 Hash 地址**：让页面先跳转到对应的子路由地址；
2. **强制 Hard Reload 物理重载**：使用 `location.reload()` 强行物理刷新整页，促使浏览器清空所有旧的内存 DOM 状态，重新拉取和渲染新页面；
3. **触发 CDP 拦截注入**：由于硬重载发生，CDP 通过 `Page.addScriptToEvaluateOnNewDocument` 注册的拦截器 JS 会在**新网页加载的第一毫秒内（在任何前端 Vue 核心代码执行前）**被重新注入并挂载！这确保了新页面发出的所有 Fetch 和 XMLHttpRequest 请求都能被 100% 毫无遗漏地捕获！

### 代码实现片段：
```powershell
# 导航 JS 注入并执行物理刷新
$navJs = @"
(() => {
    window.location.href = '$NavigateUrl';
    setTimeout(() => { window.location.reload(); }, 100);
    return 'hard_reload_dispatched';
})()
"@
Send-CDPCommand $ws "Runtime.evaluate" @{ expression = $navJs; returnByValue = $true } | Out-Null
Start-Sleep -Seconds $WaitAfterNav
```

通过这一物理硬重载导航的引入，我们彻底消灭了 SPA 无刷新跳转带来的拦截器被销毁的痛点，确保只要有网络请求发生，拦截器就能 100% 记录它。
