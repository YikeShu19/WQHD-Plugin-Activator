# P2.8离线回归fixture目录

本目录登记P2.8使用的离线合成回归样本。当前样本由`Tests/WQHDCoreByteViewPrototypeTests/StaticInspectorTests.swift`中的fixture helper在测试运行时确定性生成，不保存真实用户插件、第三方闭源二进制或网络下载样本。

## 样本目录

- `zip.valid.single-dylib-entry`：一个ZIP文件条目，覆盖归档树和文件分类候选。
- `ar.deb.outer-members`：Deb/ar外层的debian-binary、control.tar.xz与data.tar.xz成员；无扩展名的debian-binary以成员名称证据保留；只检查外层成员，不解包内部tar。
- `macho.thin.arm64-dylib`：thin ARM64 MH_DYLIB。
- `macho.universal.arm64-x86_64-dylib`：包含ARM64与x86_64两个切片的Universal MH_DYLIB。
- `macho.dylib.load-dependency`：包含LC_LOAD_DYLIB install name的thin MH_DYLIB。
- `zip.invalid.path-traversal`：包含`..`路径组件的ZIP负例，预期拒绝为malformed。
- `zip.invalid.overlapping-local-ranges`：两个ZIP local entry字节范围重叠的负例，预期拒绝为malformed。

## 维护规则

1. Fixture ID是稳定回归身份，不因测试函数重命名而改变；语义发生变化时必须审查兼容性并明确更新预期。
2. 样本必须离线、确定性生成，不访问网络、不读取用户目录、不使用真实插件二进制。
3. 每个有效样本至少断言格式身份及其关键结构，并验证JSON往返、JSON确定性和Markdown确定性。
4. 负例必须断言稳定错误类别，不以“任意抛错”代替预期。
5. 不复制P2.2—P2.6已有的每个边界负例；目录只维护代表性端到端样本。专项边界测试仍保留在对应测试中。
6. Deb/ar样本不代表内部tar已解析；Mach-O依赖与架构观察不证明dyld加载、调用或功能生效。

本目录是测试夹具管理索引，不是面向终端用户的插件样本库，也不构成真实设备、目标App或运行时验证。
