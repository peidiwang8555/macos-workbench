# 接口依据

本工作台独立实现界面、读写层与会话控制，没有获得或使用 Macs Fan Control 的原厂源码，也没有嵌入其 App 或调用其特权助手。

以下一手资料用于核对硬件协议及实机差异，访问日期为 2026-10-26：

- [Stats 的 SMC 实现](https://github.com/exelban/stats/blob/master/SMC/smc.swift)：核对 AppleSMC 消息结构、数值格式、M4 控制握手和模式键大小写差异。
- [Stats 的传感器列表](https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift)：M4 家族 CPU / GPU 传感器编号的参考。工作台逐一探测，并只展示本机成功读取的有效值。
- [macos-smc-fan 实机研究](https://github.com/agoodkind/macos-smc-fan/blob/main/docs/research.md)：M4 上 Ftst 与系统热管理进程的关系，以及写入返回值不能单独证明控制成功的边界。
- [Apple SMAppService SDK 说明](https://developer.apple.com/documentation/servicemanagement/smappservice)：v0.5.0 起使用经首次批准的持久 LaunchDaemon，应用重开后复用服务。
- [Apple 代码签名说明](https://developer.apple.com/library/archive/technotes/tn2206/_index.html)：使用稳定签名身份及指定要求，供系统识别应用更新。

上述资料中其他机器的风扇范围未硬编码为本机限制。范围、风扇数量、模式和温度均由本机运行时读取。
