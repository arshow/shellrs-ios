# 开发说明

面向开发者：构建、测试、布局规则、代码目录和约定。使用说明见 [README](../README.zh-CN.md)（[English](../README.md)）。

免费、开源（[MIT](../LICENSE)）的 ShellRS iPhone / iPad 版：SSH 主机管理、终端、SFTP 文件和云同步。连接、主机库、同步都在 Rust 核心里（[shell-rs](https://github.com/since2006/shell-rs) 的 `crates/shellrs-mobile`，经 UniFFI 生成 Swift 接口），和电脑上的 ShellRS 共用同一套逻辑和数据格式；终端模拟用 [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)。

最低 iOS 17，Bundle ID `com.shellrs.ios`（钥匙串跟它绑定，发布后不能改）。

## 构建

使用 Xcode 27.1 或更新版本构建，以启用 iPhone Duo 的完整显示区域和系统竖向栏；最低运行系统仍为 iOS 17。另需 shell-rs 那边的 Rust 工具链，外加：

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
```

1. 把 shell-rs 检出在本仓库旁边（`../shell-rs`），或用 `SHELLRS_DIR` 指过去。
2. 编核心：`scripts/build-core.sh`。它跑 shell-rs 的 `scripts/build-ios.sh`，把 `ShellRSCore.xcframework` 和生成的 `ShellRSCore.swift` 拷进 `Packages/ShellRSCore`（这两样不进库）。检出的提交和 `Packages/ShellRSCore/core-revision` 不同、或 crates 有没提交的改动时会提醒。最后跑 `scripts/licenses.py` 重写「开源许可」的清单 `ShellRS/About/Licenses.json`（进库；SwiftTerm 的许可证从它的检出里读，还没构建过 App 时沿用清单里版本相同的那条）。
3. 打开 `ShellRS.xcodeproj`。第一次构建 Xcode 会问是否信任 SwiftTerm 的构建插件 `SwiftTermBuildInfoPlugin`（只生成版本信息），选「Trust & Enable」。
4. 真机运行要签名：新建 `Config/Local.xcconfig`（不进库），写一行 `DEVELOPMENT_TEAM = 你的 Team ID`。工程文件里不写 Team，版本号只在 `Config/ShellRS.xcconfig` 里。

模拟器只编了 Apple 芯片的（`aarch64-apple-ios-sim`）。

命令行：

```sh
xcodebuild -project ShellRS.xcodeproj -scheme ShellRS \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  -skipPackagePluginValidation test
```

模拟器换成本机装了的（`xcrun simctl list devices available`）；不写 `OS=` 时 xcodebuild 找最新 SDK 的运行时，没装就报找不到设备。

## CI 与发布

GitHub Actions：编核心、跑测试（`ci.yml`）只在手动运行和推 `v<版本>` tag 时跑，推 `main` 和 PR 不跑；推 `v<版本>` tag 时签名并上传到 App Store Connect / TestFlight（`release.yml`），批准后自动提交审核。要配的密钥和发版步骤见 [构建与发布](RELEASE.md)。

## 测试

`ShellRSTests` 用 Swift Testing，宿主是 App 本身：

- 钥匙串（`AppKeychain`）在模拟器的钥匙串里用测试自己的 service 存取删；
- 主机库、凭据和终端会话用真的 `Core`，数据在临时文件夹、钥匙串在内存（`MemoryKeychain`）：密码、代理密码、口令只进钥匙串，数据文件夹里找不到；分组、排序、复制、删除时说的连带；
- 主机树（`HostTree`）是纯函数，照电脑版的规则建树、搜索；
- 状态页的读数：命令、解析、速率和每次读什么都在核心（shell-rs 的 `crates/shellrs-monitor`，电脑版「系统监控」和 Android 共用），测试也在那里（样例输出、各种登录 shell、本机 `sh` 在假 `/proc` 上真跑）；这里只在 `ServerTests` 里读一台真主机；
- 状态页（`StatusModelTests`）：选哪些主机按 publicId 存在本机，重启后读得回来，按主机列表的顺序，删掉的主机不再显示，Telnet 主机不显示；选了主机后启动先到「状态」；详情页和进程浮窗都关了才不再读详情的部分，多关一次不会少算；没打开页面不连，连没人监听的端口说「连接被拒绝」那一句，不进「最近连接」；测试连接连不上时说原因、不保存主机、填的密码不进钥匙串，表单不对时照保存时的检查说；
- 状态页每个核的细柱（`StatusPartsTests`）：一行放得下多少放多少、各行一样多（100 核是三行 34，不是 41、41、18），iPhone 上 128 核是 4 行，核少时一行、柱子宽一些；点到的是手指下那一根，空处不算；卡片上运行时长的简写只留最大的两个单位、第二个是 0 不写，网速的简写最多四个字符，999.5 B/s 起进成 1 K/s，不出现「1000」；
- 传输队列（`TransferQueue`）照电脑版的规则：一次一批、停止的批次占着队头、移出和清除；SFTP 的失败链在「无法上传：…」这种自己说原因的一节停下（同电脑版）；没连上时文件页说原因，要传的在队列里等下一次会话；下载按主机和服务器上的完整路径放，不同目录的同名文件各是各的；「已下载的文件」里同一位置的那份大小和修改时间都和服务器上的一样才算同一个，预览直接打开它、不再排队；取消预览不碰「已下载的文件」里的东西；权限照 `ls -l` 显示；
- 连一个没人监听的本机端口，看断开的原因是「连接被拒绝」那一句；关掉的终端检查连接时直接说不在；
- 同步（`SyncModel`）用两个 `Core` 经临时文件夹同步（核心的文件夹存储，测试里不上网）：创建、加入、密码不对；一边改了停一会儿自己同步出去，另一边回到前台时拿到；别处改了同步密码时等用户输入，期间改动和回到前台都不同步；被别的设备移出后重新加入；关闭后数据留着、不再同步；配置码（`SetupCodeTests`）用核心自己的金样码（shell-rs 的 `crates/shellrs-sync/testdata/v1/setup-code.txt`，里面的 WebDAV 地址没人应答，不上网）：不是配置码、没复制完整、更新版本的码在问密码前就说；密码不对打不开；密码对了就去连码里的位置（连不上，但说明解开了），失败后什么都不留；文件夹同步没有配置码；画出来的二维码读回来还是那段码。两台设备之间出码、凭码加入的全程在 shell-rs 那边测（测试里只有文件夹存储，而文件夹没有配置码）；
- 开源许可的清单（`Licenses.json`）里有 SwiftTerm、russh、tokio、UniFFI 和 Simple Icons，没有 shell-rs 自己的 crate，每一项都有许可证和全文；
- 去除广告（`PurchaseModel`，用假的 StoreKit）：StoreKit 回答前是未知、不显示广告；买了、恢复了去掉广告并 finish 交易；取消、待批准、验证失败不变；退款的更新比滞后的权益快照新；未验证的权益既不去广告也不抹掉已验证的；查询期间到了购买，不用查询的旧快照。给了 `SHELLRS_TEST_STOREKIT=1` 时 `StoreKitPurchaseTests` 用 `ShellRSTests/Purchases.storekit` 的本地交易买、恢复、退款；
- 广告（`AdsModel`，用假的 SDK）：StoreKit 回答前、买过去除广告时都不弹同意书、不初始化 SDK、不加载；同意书说不能请求就不加载，回到前台再试；每个位置一条，保留一小时后重新加载，失败后一分钟内不再试并丢掉过期的；购买后清掉、退款后回来；测试宿主里没有广告；
- AI 助手（`ChatModelTests`、`AssistantProvidersTests`）用真的 `Core` 和测试自己在本机起的假模型服务（`FakeModelService`：说 OpenAI 的 Chat Completions，按推进去的回答依次应答、记下收到的请求，不上网）：回答流式出来、保存、记用量和标题，告诉模型用哪种语言回答；流式的字和写完的回答是列表里同一行；`read_terminal` 读 SwiftTerm 屏幕上的字；请求批准时问、拒绝；帮我批准时只问危险的，停止后说「已停止。」；插入终端把命令放到 shell 的行上、不执行；保存的对话打开时是离开时的样子（模型、批准方式、用量），换模型接着同一个对话；Key 被拒时指向模型服务；没启用、没有模型服务时什么都不发；删除对话后显示它的面板重新开始；结束后会话放手，下一句开新会话。模型服务：API Key 只进钥匙串（`ai_key:<publicId>`），数据文件夹里找不到，不填 Key 保存时保留，删服务一起删；表单不对时照保存时的检查说；新对话用选的模型，模型或服务没了时回到服务的第一个、第一个服务的第一个；启用、批准方式存在本机，写法同电脑版（`approve_for_me` 等）；预设填接口类型和地址、地址认出预设、用户自己的名称不跟着改；刷新模型对列出很多的服务只加常用系列的最新一代，服务没有列表（404）时不算失败；测试连接用填的 Key 或保存的；每种失败都有自己的话；
- 终端（`TerminalSurfaceTests`）给 AI 助手的：最后几行，折行的接成一行、最后的空行不要，全屏程序时说是全屏；插入终端先 Ctrl+E、Ctrl+U 再放命令，全屏程序时不插，多行命令只在程序开了括号粘贴时插（整段包在括号粘贴里）；键盘上方那排键里的键盘按钮收起键盘（功能键面板显示着时也是），「更多 › 功能键」在功能键面板和键盘之间切换；下面停着工具时终端不接软键盘，菜单关闭时系统把焦点还回来也不接，点终端才接，只有外接键盘时照常；
- 终端旁的工具：命令片段（`SnippetsModelTests`，真的 `Core`）按电脑版的顺序列出，搜索时只留有匹配的分类，分类不能移到自己里面，删除分类连同里面的片段；历史命令（`HistoryModelTests`）多久以前、执行几次的写法，搜索每个词都要有，没连上时读不到的等终端连上再读。其余的在 `ToolModelTests`，主机是假的（`FakeHost`，照测试说的打印）：tmux 不在会话里时把命令打进终端、在的时候告诉它的客户端，名称的规则；系统服务自定义的在前，停止和重启先问，一次一条命令、做完重读；进程只在看着时读，第二次提前读好算 CPU；网络连接按协议、状态和搜索筛选；Docker 折叠、先问再做、超过等待时间不说失败、没装或没有权限各有各的话；GPU/NPU 工具卡住、读取失败或没装就停下等刷新，显存和功耗的写法；工具图标排放得下时全部看得到，放不下时边上露半个。命令和解析的测试在 shell-rs 的 `crates/shellrs-monitor`；
- 窗口（`AppModel`）：两种布局关掉显示着的终端都回到列表，关别的不动它；宽窗口「终端」页收起后是列表，换页再回来还是列表，点一行显示它，换页再回来还在，⌘W 和文件只管显示着的；⌘1–9 和上一个 / 下一个，收起了也再显示出来；快捷键在两种布局下各去哪，终端盖着或有表单弹出时不动；宽窗口启动先到「终端」页，在别的页连接或切终端回到「终端」页，凭据页和窄窗口设置里的凭据互相转换；终端字号夹在范围里、打开的终端跟着变、存了读得回来（测试用自己的 `UserDefaults`）；文件只在宽窗口有终端时开在旁边；AI 助手和文件一次只显示一个，⌘⌥B 收起显示着的、再按显示这台主机上次的工具（没有就是第一个），「设置 › 侧栏功能」的顺序和开关存在本机、GPU/NPU 默认不显示，关掉的工具从所有终端旁撤下，命令片段、历史命令和 tmux 在放不下时停在终端下面、不盖住它，放不下侧栏时侧栏让开、要侧栏时 AI 助手收起，放不下终端旁时盖住终端（终端不接键盘），窄窗口盖住终端；从 AI 助手打开它的设置时窄窗口先收起终端；关终端时结束它的对话；拖进来的文件拷一份、作为一批上传，批次结束副本删掉。

`ServerTests` 连真的 SSH 服务器，只在给了服务器时跑：信任主机密钥、密码问答、命令输出出现在 SwiftTerm 的屏幕上、检查连接（量出延迟，断开后说不在）、断开后 Enter 重连；密钥凭据登录（服务器要信任 `ShellRSTests/Support.swift` 里的测试密钥 `testKey`）；给了目标机时经 SSH 跳板连它，再给了 SOCKS5 代理时经代理连它；在终端的连接上开 SFTP：浏览、新建文件夹、上传、下载、同名时问、下载过的直接预览、没下载过的下到「已下载的文件」再预览、本机那份不一样时问（跳过就打开本机那份，覆盖就打开新的）、重命名、删除，传到一半停止再继续，传到一半终端断开、重连后自己接着传，传回来逐字节相同，预览下到一半取消后什么都不留、队列接着走；AI 助手（本机的假模型服务调工具）在终端的连接上另开通道执行命令（终端里看不到输出，在指定目录），危险的命令先问，选了不再问后同类命令直接执行，读文件，停止时结束正在执行的命令，终端重连后对话在新连接上接着进行；状态页读这台 Alpine：第二次读数有 CPU，有内存、网卡、负载、进程、系统，读过磁盘（容器的根目录是 overlay，不算磁盘），没有 systemd 就没有服务，看它不算连接过它；终端旁的工具：tmux（新建、切换、重命名、退出、结束）、系统服务（有 systemd 时停一次 `cron` 再启动）、进程（找到一个 `sleep` 并结束）、系统监控、网络连接、历史命令、Docker 和 GPU/NPU（先是没装，再放上假的 `docker` 和 `nvidia-smi`，测完删掉），Alpine 和带 systemd 的 Debian 都要跑一遍（Debian 的镜像见 shellrs-android 的 `docs/DEVELOPMENT.md`，Alpine 要装 tmux 才测得到 tmux）。用 Docker 起一台跳板和一台只在 Docker 网络里的目标机，再经跳板开一个 SOCKS5 代理（密码 `shellrs-test`）：

```sh
docker network create shellrs-test
SETUP='apk add --no-cache openssh tmux >/dev/null && ssh-keygen -A >/dev/null &&
  echo root:shellrs-test | chpasswd &&
  sed -i "s/^#\?PermitRootLogin.*/PermitRootLogin yes/; s/^#\?AllowTcpForwarding.*/AllowTcpForwarding yes/" /etc/ssh/sshd_config &&
  mkdir -p /root/.ssh &&
  echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFt1RMfeVGPOwxKiOBQ5XPK+s20chu7Z2S1c7Pj3B8F1 shellrs-test" > /root/.ssh/authorized_keys &&
  exec /usr/sbin/sshd -D -e'
docker run -d --rm --name shellrs-ios-sshd --network shellrs-test -p 127.0.0.1:2222:22 alpine:3 sh -c "$SETUP"
docker run -d --rm --name shellrs-ios-target --network shellrs-test --network-alias target alpine:3 sh -c "$SETUP"
ssh -f -N -D 127.0.0.1:1080 -p 2222 root@127.0.0.1

TEST_RUNNER_SHELLRS_TEST_SSH=127.0.0.1:2222 \
TEST_RUNNER_SHELLRS_TEST_SSH_PASSWORD=shellrs-test \
TEST_RUNNER_SHELLRS_TEST_SSH_TARGET=target:22 \
TEST_RUNNER_SHELLRS_TEST_SOCKS=127.0.0.1:1080 \
xcodebuild … test
```

（`xcodebuild` 把 `TEST_RUNNER_` 开头的变量去掉前缀交给测试；用户名用 `SHELLRS_TEST_SSH_USER`，默认 root；目标机和代理不给就跳过那两个测试。代理在跳板上解析 `target`。）

## iPhone Duo 与 iPad

窗口为 regular 宽度、且可用宽度至少能容纳侧栏 220pt、终端 400pt 和分隔线时，使用侧栏与右侧页面；空间不够时使用手机标签页和全屏终端。判断与设备型号无关，iPhone Duo 内外屏、普通 iPhone 横屏、iPad 分屏和可调整窗口使用同一套规则。

宽布局像后台管理系统：左侧侧栏是菜单（状态、主机、终端、凭据、设置；可收起），右侧显示选中的页面，占满侧栏以外的宽度。「终端」页和 iPhone 一样是打开的终端列表，不用标签条：点一行在原处显示这个终端，左上角「收起」回到列表；一个终端都没开时显示最近连接，启动时默认打开这一页。显示着的终端换到别的页再回来还在，收起后再回来是列表；登录在等回答的终端行尾有钥匙。在别的页连接主机（主机列表、状态卡片、状态详情）或用 ⌘1–9、上一个 / 下一个，都会切到「终端」页显示那个终端；⌘W 和文件只对显示着的终端起作用。「主机」页和 iPhone 一样在最近连接后面有一条广告，地方大，用原生广告（iPhone 上是横幅）。「状态」页是卡片网格，每张至少 320pt，放得下几列放几列，同一行一样高；点卡片在右侧推入详情，和 iPhone 一样。凭据是侧栏里单独的一页，设置里就不再列凭据（窄窗口仍在设置里）。各页和窄窗口的标签是同一个选择（`AppModel.tab`），宽窄切换时留在同一页；宽窗口在「凭据」页时变窄，转到设置里的凭据列表，变宽再回来。终端右边是工具（同电脑版右侧栏：命令片段、历史命令、文件、AI 助手、tmux、Docker、系统服务、进程管理、网络连接、系统监控、GPU/NPU），终端栏上一个「侧栏」按钮开关，面板上面一排图标切换，一次显示一个，按主机记住显示哪个，App 运行期间保留；「文件」打开在当前终端的连接上，AI 助手的命令也在这个连接上另开通道执行。工具 320pt，AI 助手 360pt（同电脑版）；侧栏、终端和右边的工具三栏放不下时，临时隐藏侧栏，关闭工具后恢复。连终端和工具双栏也放不下时（窄窗口也是），终端栏上换成「工具」菜单，会往终端里打字的命令片段、历史命令和 tmux 停在终端下面占一半，让出软键盘的位置，点终端时收起它、键盘回来；其余的以全窗口页面盖在终端上；主动打开侧栏会收起占用空间的工具。

折叠、展开和调整窗口只改变外壳：SSH 会话、SwiftTerm 缓冲区、当前终端、SFTP 目录和传输队列保留。「收起」只收起终端，不清除会话选择；显示着的终端换布局后继续显示（宽窗口在别的页时变窄，终端不盖住标签）。编辑器、认证和文件详情由根视图呈现，未提交的表单与密码保留在内存，不因切换布局而取消或提交。目录的选择、重命名输入和文件导入也独立于文件面板保存。当前页面和设置导航路径保留。

iOS 27.1 使用系统竖向工具栏和标签栏。终端背景可以延伸到安全区外，文字和操作控件遵守安全区；自定义终端区域通过 `reservedRegions` 避开活动折叠区域及相机遮挡，使用最大的无遮挡矩形，面积相同时优先上方、左方。旧系统使用现有安全区布局。终端按当前视图尺寸和显示比例通知远端 PTY，忽略无效的过渡尺寸，并在字符行列不变而像素尺寸变化时照常更新。

### Duo 验证

在 Xcode Device Hub 安装 iOS 27.1 运行时并选择 iPhone Duo；基础回归命令：

```sh
xcodebuild -project ShellRS.xcodeproj -scheme ShellRS \
  -destination 'platform=iOS Simulator,name=iPhone Duo,OS=27.1' \
  -skipPackagePluginValidation ARCHS=arm64 test
```

模拟器测试使用正常的临时签名，不要加 `CODE_SIGNING_ALLOWED=NO`，否则钥匙串测试会因缺少授权失败。`AppLayoutTests` 验证布局预算及折叠区域避让；`AppModelTests` 验证连续切换、文件状态、搜索和呈现路由；`TerminalSurfaceTests` 验证旧宿主无法移走新宿主的终端、表单后的终端不会抢焦点，以及像素尺寸变化与无效尺寸过滤；`PresentationContinuityTests` 用真实呈现的编辑器验证宽窄切换后仍是同一表单、未提交输入保持。设置上文真实服务器变量后，`ServerTests` 还会验证认证期间切换布局不会取消连接，并用远端 `stty size` 检查终端尺寸。

人工验收覆盖：关闭、展开、半折叠及两种方向，内屏左右分屏，连续快速折叠；分别在编辑主机/凭据、认证输入、同步登录、扫配置码、文件详情/预览、目录重命名和传输期间切换。扫码要在真机上验：模拟器没有相机，扫码页只剩粘贴。检查输入、焦点、当前目录与进度保留，系统竖向栏、终端列表和断开提示均可操作且无遮挡。接外接键盘和使用中文输入法各验证一次，运行持续输出与全屏终端程序确认重绘正常；同时回归 iOS 17、普通 iPhone 和 iPad 宽窄窗口。

- **只开一个窗口**（`Config/Info.plist` 显式禁用多场景，检查构建产物仍为 `false`）：一个终端只有一个 SwiftTerm 视图，两个窗口会抢。
- **确认框**：宽窗口里用居中的 alert，窄窗口用底部的动作表（`View.confirmation`）；`confirmationDialog` 在 iPad 上是弹出框，挂在整个列表上就指着列表正中，和要删的那一行对不上。
- **拖文件进来上传**：从别的 App 拖到文件列表上，落下时先拷一份（来源 App 随后就收回），同一次拖进来的是一批。
- **文件列表只在「选择」时给选择绑定**：iPad 上的 `List(selection:)` 不进编辑模式也能选，点文件夹就成了选中这一行，进不去（iPhone 要进编辑模式才选，所以没这个问题）。
- **硬件键盘**：显示终端后（新打开、从列表点开、⌘1–9），接着键盘才把焦点给终端，直接就能打字；没接不抢，免得弹出软键盘。
- **收起软键盘**：终端键盘上方那排键最右边的键盘按钮（`keyboard.chevron.compact.down`，系统里收起键盘的图标）收起键盘。SwiftTerm 原本拿它把键盘换成自己的功能键面板（F1–F10、Home、PgUp 等）：它改了 `inputView` 再调 `reloadInputViews()`，`TerminalSurface` 的视图重写 `reloadInputViews()` 接住这一下，改成收起；功能键面板挪到终端栏的「更多 › 功能键」，用 SwiftTerm 自己的 `toggleInputKeyboard:` 切换（SwiftTerm 改了名字时这一项什么都不做）。在终端上往下拖也能收起。AI 助手里点对话、往下拖对话都收起键盘，没接硬件键盘时发送后也收起，把地方让给回答。
- **外观**在设置里选择跟随系统、浅色或深色，默认跟随系统；选择保存在本机，重启后继续使用。
- **终端字号**在设置里，10–28、默认 13（同电脑版），存在本机、不同步。

快捷键的名字和按键照电脑版，按住 ⌘ 看得到；SwiftTerm 不处理带 ⌘ 的键，终端里也能用，⌘C、⌘V 是系统「编辑」菜单的，到终端自己的拷贝、粘贴。快捷键一览见 [README](../README.zh-CN.md#键盘快捷键)。

新建、搜索、设置在窄窗口的终端盖着时、有表单弹出时不响应，免得在看不见的地方弹窗。电脑版的 ⌘T 是新建本地终端，iOS 没有本地终端，不占这个键。

## 目录

- `ShellRS/App`：入口、`AppModel`（核心、主机、同步、打开的终端、窗口的状态和快捷键做的事）、`AppKeychain`、`RootView`（按窗口宽窄选布局；前后台切换时告诉同步，回到前台时检查终端的连接）、宽窗口的侧栏菜单和右侧页面（`WideRoot`、`Sidebar`）、快捷键（`AppCommands`）、确认框（`Confirmation`）、设置页（去除广告、云同步、外观模式、终端字号、侧栏功能、关于）、表单里带标签的输入框。
- `ShellRS/Hosts`：`HostsModel`（主机、分组、凭据的快照和改动）、主机树（`HostTree`：分组在前、主机在后，搜索同电脑版：结果里分组全部展开，折叠只管这次搜索，不改存着的展开状态）、主机列表、主机表单（认证、跳板、代理、测试连接、在状态页面中显示、分组）、测试连接（`ConnectionTest`）、分组表单、主机标记（`HostMark`：探测到系统后是它的图标和品牌色）。
- `ShellRS/Status`：状态页。`StatusModel`（选了哪些主机；页面显示时每台一个 `HostMonitor`：连接、每 3 秒照核心的 `StatusReader` 读一次，读什么、速率和最近 3 分钟的曲线由它算，每次连接一个新的）、`StatusReading`（页面从读数里多取的：运行时长、有流量的网卡、核数）、列表和卡片（`StatusView`）、详情页（`HostStatusView`）、进程浮窗（`ProcessPanel`）、圆环、仪表行、每个核的细柱和曲线（`StatusParts`）。
- `ShellRS/Credentials`：凭据列表（窄窗口在设置里，宽窗口是侧栏的一页）和表单（密码；私钥粘贴、从文件读、生成）。
- `ShellRS/Terminal`：`TerminalSession`（连接、问答、终端的事件，开在它连接上的各个工具）、`TerminalSurface`（SwiftTerm 的视图和委托，**只有这个文件 import SwiftTerm**：它的 `Terminal`、`TerminalOptions` 和核心的重名）、窄窗口的终端页（`TerminalScreen`）、宽窗口的「终端」页（`TerminalWorkspace`：列表、显示着的终端或开始页）、开始页、问答、打开的终端列表（`SessionsView`，两种布局共用）。
- `ShellRS/Files`：`FilesModel`（终端连接上的 SFTP 会话、传输队列、断开后接着传）、`TransferQueue`（照电脑版的队列）、目录浏览（拖进来上传）、文件简介（`FileInfoView`：点文件先看这里，预览和下载都从这里开始）、传输队列页（`TransferControls`：传输条、队列和简介共用的停止 / 继续 / 取消按钮）、已下载的文件。
- `ShellRS/Sync`：`SyncModel`（什么时候同步、等用户处理的事、建立和加入等操作）、云同步页、WebDAV / S3 的登录表单、同步密码（创建、加入、更换）、配置码（`SyncCodeShowView`：把这个同步的配置码显示成二维码，可复制、分享；`SyncCodeScanView`：扫码或粘贴别的设备的配置码，再去输同步密码；`CodeScanner`：系统的扫码器，**只有这个文件 import VisionKit**）。
- `ShellRS/Assistant`：AI 助手。`AssistantModel`（模型服务，本机的启用、默认模型和批准方式）、`ChatModel`（终端旁的一个对话：会话、流式的回答、调用和批准、历史）、终端旁的面板（`AssistantPane`：对话、调用和批准卡片、输入框、历史对话）、回答的 Markdown（`MarkdownText`：段落、标题、列表、引用、代码块，块内的标记交给 `AttributedString`，不加载图片）、「设置 › AI 助手」（`AssistantSettingsView`）、模型服务表单（`ProviderEditor`：预设、接口类型、地址、Key、模型，刷新模型、测试连接）。
- `ShellRS/Tools`：终端旁的工具共用的零件。`SideTool`（有哪些工具、顺序、图标和名称，`key` 同电脑版设置，发布后不改）、`ToolStrip`（图标排、「工具」菜单、停在终端下面的布局 `DockingTools`）、`ToolPage`（工具页的标题栏、搜索框、没连接或读取失败怎么显示、详情表单、先问再做、底部的提示、只在看着时读 `whileConnected`）、`HostTool`（`HostExec`、`askHost`、两次读取之间的 `Pause`）、「设置 › 侧栏功能」（`SideToolsSettingsView`）。
- `ShellRS/Snippets`、`History`、`Tmux`、`Docker`、`Services`、`Processes`、`Connections`、`Gpu`：各一个模型和一个页面，和 shellrs-android 的同名文件对应；命令和解析在核心，模型在终端连接旁边的通道里读和执行（`TerminalSession.exec`）。片段和主机在同一个库里、一起同步。进程的表格（`ProcessTable`）和状态页的进程浮窗共用，结束进程（`EndProcess`）GPU/NPU 也用。Docker 的启停和删除用 `execWithin`，最多等 30 秒加每个容器 10 秒，到时没结果就说可能仍在进行。系统监控是 `Status/TerminalMonitor` 和 `MonitorPane`，内容是状态详情页的那几节（`HostStatusSections`，经 `HostReadings` 取读数）。
- `ShellRS/Describe`：核心的错误和失败翻成文案（SFTP 的在 `DescribeSftp.swift`，同步的在 `DescribeSync.swift`，AI 助手的在 `DescribeAssistant.swift`，终端旁的工具的在 `DescribeTools.swift`），删除前说的连带。
- `ShellRS/Ads`：`AdsModel`（什么时候弹同意书、初始化 SDK、给每个位置加载广告）、`GoogleAdsService`（Google Mobile Ads 与 UMP，**只有它和两个广告视图 import Google 的 SDK**，都包在 `#if canImport` 里）、横幅和原生广告的视图（`BannerAdCard`、`NativeAdCard`）、列表里的广告一节和开始页的卡片（`AdViews`）。
- `ShellRS/Purchases`：「去除广告」的 StoreKit 2 适配层（`PurchaseStore`）和状态（`PurchaseModel`）。
- `ShellRS/About`：随 App 打包的开源许可清单 `Licenses.json`（`scripts/licenses.py` 生成，不手改）及读取模型。设置不再提供许可列表页面。
- `ShellRS/Assets.xcassets/AppIcon.appiconset`：App 图标。`Design/AppIcon.svg` 由电脑版的定稿 `assets/logo/shellrs.svg` 改来：底板放大铺满画布、去掉圆角（iOS 自己切圆角），图案相对底板的大小和位置不变。改了 SVG 就重新出图：`qlmanage -t -s 1024 -o /tmp Design/AppIcon.svg`，再 `magick /tmp/AppIcon.svg.png -alpha off -define png:color-type=2 ShellRS/Assets.xcassets/AppIcon.appiconset/AppIcon.png`（App Store 不收带透明通道的图标）。
- `ShellRS/Assets.xcassets/OS`：系统图标，和电脑版是同一套 [Simple Icons](https://simpleicons.org)（CC0），按核心的 `HostOs.key` 命名。
- `ShellRS/Localizable.xcstrings`：全部文案。`ShellRS/InfoPlist.xcstrings`：`Info.plist` 里给用户看的话的英文（要相机权限时说的那句）。
- `Packages/ShellRSCore`：核心的 Swift 包（xcframework + 生成的接口）。核心自带 SQLite（rusqlite 的 bundled），App 目标的「Other Linker Flags」里多一个 `-lshellrs_mobile`，让它排在谷歌广告 SDK 带来的 `-lsqlite3` 前面：不然链接器把核心的 `sqlite3_*` 都接到系统的 libsqlite3 上，各版 iOS 的 SQLite 不同，Debug 构建（不去掉没用到的代码）还会引用只有 iOS 27 才有的 `sqlite3_set_errmsg`，在 iOS 26 及更早的真机上一启动就被 dyld 终止。
- `ShellRS/PrivacyInfo.xcprivacy`：App 自己的隐私清单（不跟踪；required-reason API）。
- `Config`：`ShellRS.xcconfig`（Bundle ID、版本、广告和内购的 ID）、`Info.plist`（含扫配置码要的 `NSCameraUsageDescription`）、`ExportOptions.plist`（上传 App Store 时导出用）；`Local.xcconfig` 不进库。
- `.github`：CI 和发布的工作流，两者共用的编核心一步（`actions/core`）。
- `scripts`：`build-core.sh`（编核心）、`licenses.py`（开源许可的清单）、`license-texts`（crate 没带许可证文件时用的标准全文）。

## 约定

- **核心不产出文案。** 失败是一串类型化的环节（`Failure.links`），`Describe` 逐节翻译、用「: 」连起来，措辞照电脑版的 `locales/*.yml`；`switch` 写全，核心加了变体这里就编不过，要补上文案。
- **文案**：中文是源语言，代码里直接写中文（`Text("主机")`、`String(localized:)`），英文在 `Localizable.xcstrings`；用词照 shell-rs 的 `CLAUDE.md` 用词表。插值先转成 `String`（`%@`）；数量用 `Int`（`%lld`），英文在 String Catalog 里分单复数。三目运算挑两个字面量交给 `Text`、`Button`、`navigationTitle` 时走的是 `String` 的重载、不翻译，每个分支要写成 `String(localized:)`。
- **秘密只进钥匙串**：密码、口令经核心写进 `AppKeychain`（`AfterFirstUnlockThisDeviceOnly`，不随备份去别的设备，靠 ShellRS 自己的同步走），数据库里没有秘密。
- **事件只拉不推**：每个核心对象一个 `Task` 循环 `nextEvent()` 到 `nil`，在主 actor 上更新模型。
- 核心的 `Group` 和 SwiftUI 的 `Group` 重名，视图里用别名 `HostGroup`。
- **测试连接**（同电脑版主机对话框的「测试连接」）：用表单里现在的值登录一次（核心的 `testHost`：照保存时检查表单，填的密码只在内存里、只给这一次连接用，凭据、代理和正在编辑的主机的动态验证码用保存的），不保存主机、不进「最近连接」；要信任主机密钥、要密码时照常问，信任的密钥照常存进 `known_hosts`。结果写在按钮下面，表单里登录相关的值一改就清掉。只有 SSH 主机有：Telnet 在 iOS 上连不了。
- **主机已有终端时先问**（同安卓）：点主机、状态卡片和主机详情的「打开终端」都走 `AppModel.openTerminal(on:)`，这台主机在终端列表里已有终端（断开的也算）时先问是进入它还是新开一个，有好几个时逐个列出、标明状态（`OpenTerminalPrompt`，挂在 `RootView` 上）；进入断开的只是显示它，不自动重连。Telnet 主机照旧说不支持，不问。
- **状态页**：显示勾了「在状态页面中显示」的 SSH 主机的负载、CPU、内存、网络和磁盘，点进去是详情（CPU 的用户 / 系统 / I/O 等待 / 虚拟机窃取和每个核、1/5/15 分钟负载、内存和交换空间、每块网卡和 TCP 连接数、每个挂载点和每块盘的读写和繁忙程度、失败的 systemd 服务、系统信息），可以直接打开终端。进程是单独的浮窗（iPad 上是弹出框，iPhone 上是约占八成屏的表单，可以拉到全屏），从卡片或详情页的工具栏打开：一张表，表头「CPU」「内存」点哪列按哪列从大到小排（选中的那列表头是强调色加箭头、数字加粗），列出一次读数里的全部进程；浮窗开着时才读进程，和详情页一样（`HostMonitor.showDetails` / `hideDetails` 计数，详情页上再开浮窗、关掉其中一个都不停）。样子照电脑版：卡片上 CPU、内存、主磁盘是三个圆环，网速和 1 分钟负载在旁边（窄侧栏放到下面），圆环间距取放得下的最大的，每张卡片按三个圆环算，各张对齐；网速是数字加小一号、淡一些的单位（2 K/s、900 B/s、10.7 M/s，1024 进位，最多四个字符），宽度按最宽的留，网速变了不换行、不挤动圆环；卡片名字右边两个按钮（只有图标，不带底色）：查看进程（没连上或不是 Linux 时变淡、不能点）、打开终端，窄侧栏里放到卡片底部和负载一行；卡片本身是按钮不是导航链接（没有右箭头），点别处打开详情；「在线」前的圆点连上后先是橙色、一明一暗，要两次读数才有的 CPU 和网速出来后变绿（减弱动态效果时只明暗不缩放）；卡片上的运行时长是简写（「12d 6h」「15h 8m」「8m」，最大的两个单位，第二个是 0 就不写），「在线 · 延迟 · 运行时长」放不下一行时运行时长整个换到第二行，不从中间断开；详情页里仍是「12 天 6 小时」；点 CPU 圆环像翻卡片一样翻到背面（减弱动态效果时改为淡入淡出），背面是大中小三个套在一起的圆环，由外到内是 1、5、15 分钟负载占核数的比例，不显示数字（读屏会读出负载值），所有卡片一起换，记在本机（`UserDefaults` 的 `statusShowsLoad`），再点换回，旁边的「负载 x」照样显示、不让布局跳动；内存圆环同样能翻到交换空间（主机没开交换空间时不能翻，`statusShowsSwap`），磁盘圆环翻到 I/O 繁忙程度（最忙那块盘有 I/O 在进行的时间占比，同 `iostat` 的 %util，详情页每块盘旁也有，`statusShowsDiskBusy`），为此 `/proc/diskstats` 改为每次都读；点卡片别处照样打开详情；详情页 CPU、内存先是圆环和几个数字，再是曲线；每个核是一根从下往上填的细柱，一行放得下多少放多少、各行一样多（iPhone 上 128 核 4 行），点一根看是哪个核、占多少。颜色同电脑版：绿，70% 起橙，90% 起红，红的另有警告图标，不只靠颜色。选哪些主机存在本机（按 publicId，`UserDefaults` 的 `statusHosts`），不同步：电脑版没有这个列表，同步的数据格式也没有这个字段。读数照电脑版「系统监控」：一条命令、`sh -c` 单引号包住、只用 shell 内建命令读 `/proc`（详情页的进程同电脑版「进程管理」的读法），磁盘和失败的服务每 30 秒读一次；磁盘比电脑版多去掉 `/etc/` 下的挂载（容器从宿主机挂进来的 `hosts`、`resolv.conf` 等，`df` 把它们和宿主机的盘一起列出）；只支持 Linux，别的系统说是什么系统。页面显示时才连（核心的 `watchHost`：和打开终端一样登录，但不进「最近连接」、不重新探测系统），离开页面 30 秒后断开，进后台马上断开；网络断开 15 秒后重连，要用户回答的（主机密钥、密码）在卡片上说，点卡片回答。窄窗口选了主机时启动先到「状态」，没选时先到「主机」；宽窗口启动先到「终端」页（最近连接）。窄窗口是第一个标签，每台主机一张卡片（列表里各占一节，仍能左滑移除），圆环比宽窗口小一点（48pt，宽窗口 56pt，线宽按比例），不放广告；宽窗口是侧栏菜单的第一项，卡片排成网格，详情在右侧推入，网格里第一张卡片后面的一格是原生广告（至少有一台主机时），和同一行的卡片一样高。
- **凭据在设置里**（窄窗口）：设置的第一组（去除广告之后），推到凭据列表。宽窗口的凭据是侧栏里单独的一页，设置里不列。凭据表单和同步的各步都是窗口的表单，换布局不丢。
- **终端各自记着打开时的主机**（同电脑版的标签）：编辑、删除主机不碰已打开的终端；重新连接时按保存的主机再连。
- 断开的终端按 Enter 重连、按 Space 关闭（同电脑版），也有按钮。连着的终端只有「断开连接」，断开的同时从列表里去掉；自己断掉的（掉线、远端退出）留在列表里，菜单是「重新连接」和「关闭」。
- **回到前台时检查每个终端的连接**（`checkAlive`）：在后台时被系统关掉的，马上显示断开条；5 秒没回应的不主动断开（可能只是慢，断了会结束服务器上正在跑的程序），只是不显示延迟，等核心的心跳放弃（约一分半）再显示断开条。
- **SFTP 开在终端自己的连接上**（同电脑版右侧栏的「文件」，堡垒机上不用再登录一次）：终端断开它就断，终端重连后它自己开回来，传到一半的批次接着传，不再问是否续传（已经说过「继续」）。手机上的连接断了不会回来，所以不等引擎重试，终端一断就放下会话。
- **传输一次一批**，排队在 App 里（同电脑版）。下载放 `Documents/Downloads/<主机名>/<服务器上的完整路径>`（「文件」App 的「我的 iPhone › ShellRS」里看得到；主机名里的 `/`、`:` 换成 `-`；文件页里的「已下载的文件」直接打开这台主机的文件夹）：只按文件名放的话，不同目录、不同主机的同名文件会撞在一起，问覆盖时也分不清本机那份是哪来的。点文件先弹出简介（大小、修改时间、权限、所有者、位置），预览就是下载到「已下载的文件」、下完用快速查看打开（不另设缓存，预览过的留在那里，用户自己删），超过 20 MB 的先问一句：那里同一位置已有一样的（大小、修改时间都和服务器上的一样，下载会带上服务器的修改时间）就直接打开，不一样（服务器上改过）就和下载一样问要不要覆盖，跳过就打开本机那份。传输条、队列和简介里都有按钮：传输可以停止（留着进度，之后继续）或取消（连下了一半的一起丢掉），预览只能取消，关掉简介时没下完的预览也取消；上传先把选的文件拷进临时目录（选的文件到时可能已经拿不到；拖进来的在落下时拷），批次结束就删，启动时清掉上次留下的。
- **什么时候同步**（照核心 README，同电脑版）：启动和回到前台（一分钟内只一次）、改了要同步的东西后停 5 秒（`status().hasChanges` 为真才排）、进后台前有改动就借系统给的后台时间同步一轮；不定时轮询。出错只写在云同步页；要用户处理的（别处改了同步密码、被重置、被移出、一次删很多、登录被拒）弹一次提示、设置标签上有标记，处理完之前不自动同步。位置只有 WebDAV 和 S3，WebDAV 密码、S3 Secret Key 和同步密钥只进钥匙串（账户名同电脑版）。
- **配置码**（同电脑版，格式在 shell-rs 的 `crates/shellrs-sync/FORMAT.md`）：开着同步的设备在云同步页「显示配置码…」，是一段文本和同一段文本的二维码，里面是同步位置和登录密钥，用同步密码加密；导出不问密码，但要联网读一次同步位置。没开同步的设备选「加入已有的同步」，扫码或粘贴后只输同步密码。云同步页里配置码单独成组（标题「配置码」），不和「开启同步」的 WebDAV、S3，也不和同步位置放在一组（同电脑版，用户定的）。解开和加入都在核心里（`joinWithSetupCode`），登录密钥不经过 App；App 只用 `isSyncSetupCode` 认出是不是配置码（相机读到别的二维码不理会）、用 `checkSyncSetupCode` 在问密码前说出不对的地方。扫码用 VisionKit 的 `DataScannerViewController`：没有它的设备（A10 的旧 iPad、模拟器）和没给相机权限时只能粘贴；粘贴用系统的 `PasteButton`，不弹「允许粘贴」。二维码用 Core Image 生成，白底黑码，深色模式下也一样（颜色是给相机读的数据）。
- **开源许可**：清单只列 iOS 上真链接进 App 的（shellrs-mobile 的普通依赖，不含过程宏和 shell-rs 自己的 crate，加上 SwiftTerm 和 Simple Icons）；可以选许可证的（`MIT OR Apache-2.0`）列选用的那个，MIT 优先；同时适用几个的全列。升级依赖后重跑 `scripts/build-core.sh`，`Licenses.json` 跟着改动一起提交。
- **AI 助手**（同电脑版和安卓版，核心是 shell-rs 的 `crates/shellrs-assistant`）：默认关闭，在「设置 › AI 助手」打开。模型服务和主机一起在主机库里、跟着同步，API Key 只进钥匙串（`ai_key:<publicId>`）；启用、默认模型和批准方式是本机的（`UserDefaults` 的 `assistantEnabled`、`assistantProvider`、`assistantModel`、`assistantApproval`，批准方式的写法同电脑版），不同步；对话存在数据文件夹的 `assistant.db`，不同步。每个终端一个对话（`TerminalSession.openAssistant`），第一句话时在终端当时的连接上开会话；一个会话只对一个连接和一个模型，换模型、终端重连都结束会话，下一句话在同一个对话上开新会话；终端断开时停止这一轮，关掉终端时结束。`read_terminal` 由 App 从 SwiftTerm 的屏幕回答（`TerminalSurface.recentText`，折行接成一行）；命令和读文件由核心在连接上另开通道执行，按批准方式先问；「插入终端」把命令放到 shell 的行上由用户自己执行（全屏程序时不插，多行命令只在开了括号粘贴时插）。完全访问权限要先确认。回答里的链接打开前先问，只认 http / https，不加载图片。流式的字每 50 毫秒显示一次（Markdown 每次都要重排）。iOS 18 起同安卓：手指拖动后不再跟随最新，回到底部再跟随；iOS 17 没有滚动阶段的接口，一直跟随。「继续」「发送」在 String Catalog 里用自己的键（`assistant.continue`、`assistant.send`）：中文相同的键已经是传输的「继续」（Resume）和网速的「发送」（Sent）。工具里同一个中文英文不同的也这样（`service.state.active`、`docker.networks` 等）。
- **代理命令**是电脑版的（同 OpenSSH 的 ProxyCommand），手机上不能运行：主机表单只在主机原本就有代理命令时列出这一项、照样保存，连接时核心说要在电脑上连接。
- 核心接口缺东西就改 shell-rs 的 `crates/shellrs-mobile`（单独提交、照那边的规矩测），再更新 `core-revision`、重跑 `scripts/build-core.sh`。
