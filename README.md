# DYMMars — iOS 抖音「小火人」火星自动领取插件

在抖音 iOS 客户端进程内注入的 tweak，自动领取聊天「小火人」已产出的**火星**（`reward_type == spark`），
支持**每天定时自动领取**和**手动一键领取**。

- 领取协议与 [NukeApp-OSS](https://github.com/dartcv/NukeApp-OSS)（MIT）的 `SparkClaim` 一致：
  - 任务列表：`GET https://api.amemv.com/aweme/v1/im_communication/flame_achieve/get/?conversation_short_id=…&need_pet_elf=true`
  - 领取：`POST https://api.amemv.com/aweme/im/growth/pet/task/reward`
  - `status_code == 0` 成功；`996004` 已领过。
- 网络请求全部走抖音自己的 `TTNetworkManager`（MetaSec 自己签名、自己带登录态），插件不碰签名算法。
- 会话数据来自抖音自己的 IM SDK：hook `TIMXOConversationManager` / `TIMXOConversation` 记录会话
  `conversation_id / conversation_short_id / type`，配合 `AWEIMUserDBManager` 好友库按火花天数筛选。

## 安装

任选其一：

1. **越狱（rootless / roothide / rootful）**：装对应 `.deb`（Filza / Sileo / Zebra 安装），注销或重启抖音。
2. **巨魔 / 自签注入**：把 `DYMMars.dylib` 注入到抖音 IPA（TrollFools / LiveContainer Tweaks 文件夹 / ESign 注入），
   重签安装。需要已砸壳的抖音 IPA。
3. 构建产物见本仓库 Releases（每次 push 自动构建）。

注入完成后：

1. 打开抖音 → **设置 → 火星助手**（如果设置页里没有入口，设置页右下角会有一个 🔥 悬浮按钮兜底）。
2. 先打开一次抖音「消息」页（让插件记录会话短 id），回到火星助手页点「立即领取火星」验证。
3. 打开「每天自动领取」，设置时间。
4. 有问题就点设置页里的「复制诊断信息」，把内容发给开发者，一眼定位。

## 构建

需要 Theos：

```bash
git clone https://github.com/roothide/theos $THEOS --recursive
cd DYMMars
make package FINALPACKAGE=1                                  # rootful / 默认
make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1    # rootless
make package THEOS_PACKAGE_SCHEME=roothide FINALPACKAGE=1    # roothide
```

dylib 在 `.theos/obj/…/DYMMars.dylib`；deb 在 `packages/`。也可直接用 GitHub Actions（本仓库自带）。

## 工作原理

```
抖音启动 → tweak 注入
  ├─ hook TIMXOConversationManager initWithRootObject: → 记下 manager + root
  ├─ hook TIMXOConversation 各工厂方法 → 反射提取 {cid, shortId, type} 并缓存
  │
  ├─ 设置页 hook AWESettingsViewModel.sectionDataArray → 插入「火星助手」入口
  ├─ （兜底）AWESettingBaseViewController → 悬浮 🔥 按钮
  └─ 定时器(30s) + 前台通知 → 到点且今天没领过 → 跑一轮：
       1. AWEIMUserDBManager 取好友（有火花字段就只挑火花>0 的）
       2. manager.conversationIDFor1to1ChatWithOtherUserID:inbox: 找会话 id
       3. TIMXOConversation 工厂拿 conversation_short_id（conversation 前缀优先，拿不到查缓存）
       4. GET flame_achieve → 递归解析 new_task_list/sub_tasks：
          task_status==2 && reward.reward_type=="spark" && button_config.interaction.type==4
       5. POST pet/task/reward 领取（JSON 请求体，运行时找/生成 JSON 序列化器）；成功后重读任务列表继续
```

## 限制与说明

- **只领不造**：只领取已产出的火星任务，不帮你完成任何任务、不发消息、不喂食。
- **要抖音在运行**：iOS 杀后台就没了。到点不在线也没关系——下次打开抖音（前台）会补领当天那轮。
- **首次要开一次消息页**：会话短 id 来自抖音 IM 本地数据；插件会缓存下来，之后跨重启可用。
- **版本适配**：面向抖音 40.x/41.x 的类名（`TIMXO*`、`AWESettingsViewModel`）。抖音改版后如果 hook 失效，
  插件会静默降级（日志里能看到），不会崩。
- **风控**：批量自动化有账号风控/限流风险，只建议自己的主账号小规模使用，频率极低（每天每会话 1 次）。
- 仅供学习交流，请遵守平台规则，风险自负。

## 更新记录

- **1.0.2**：短 id 提取改为「conversation 前缀优先」两遍扫描（防误取用户短号）；领取接口缺 `status_code` 不再误判成功；运行中切号自动中止；回调块保活；设置页增加「复制诊断信息」、运行转圈、日志页自动刷新/复制；设置入口注入失败时在设置页自动放一个 🔥 悬浮按钮兜底。
- **1.0.1**：修复「参数不合法」——POST 领取请求改为 JSON 请求体（运行时发现/动态生成 JSON 序列化器）；被拒时记录服务器返回的完整错误内容。
- **1.0.0**：初版。

## 文件

```
Makefile
control                  # deb 元数据
DYMMars.plist            # 注入过滤器（com.ss.iphone.ugc.Aweme）
Tweak.xm                 # Logos hook（IM 捕获 + 设置入口 + 兜底按钮）
Sources/DYMMarsManager.m # 调度、目标收集、领取流程
Sources/DYMMarsNetwork.m # TTNetworkManager 动态调用封装 + JSON 序列化器
Sources/DYMMarsReflect.m # KVC + ivar 反射工具
Sources/DYMMarsSettingsViewController.m # 设置页
.github/workflows/build.yml
```

## 协议

MIT。领取协议逻辑参考 NukeApp-OSS（MIT，© 2026 dartcv）。
