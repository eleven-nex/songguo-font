<div align="center">
  <img src="lara.png" alt="松果字体" width="180">
  <h1>松果字体</h1>
  <p><b>iPhone 全局换字体，简单好用，全中文。</b></p>
</div>

## 这是什么

松果字体是松果应用坞做的换字体小工具。不用越狱，选一款喜欢的字体，点一下，整个手机的字体就换了。

## 怎么用

1. 签名安装后打开 App。
2. 在「初始化」页点一键初始化。
3. 去「字体库」挑字体，先下载，再点应用。
4. 手机自动注销一下，回来字体就变了。

不想用了，点「恢复原字体」就能换回来。也可以自己导入字体文件。

## 支持范围

- 系统：iOS 17.0 – 18.7.1、26.0 – 26.0.1、27.0 – 27.2.1（18.7.2+、26.1+、27.3+ 暂不支持）
- 换字体是临时的，**重启手机后会自动恢复原字体**，想再用重新初始化、再应用一次就行。不改系统文件，不伤机。
- 键盘、表情和少数写死字体的 App 换不到，是正常现象。

## 字体投稿

有好看的字体想分享？欢迎投稿。

- 作者把自己的字体源地址，通过 Issue 或 Pull Request 发到数据仓 [songguo-font-data](https://github.com/eleven-nex/songguo-font-data)，审核通过后就会加进云端字体库，大家打开 App 就能看到。
- 不想等审核的，也可以在 App 字体库里点「本地添加作者源」，把地址粘贴进去直接用。

## 怎么写字体源配置文件

想自己做一个字体源，只需要两个文件，都是普通的文本文件，照着下面的例子改就行。

### 1. fonts.json：你的字体列表

```json
{
  "repo_name": "我的字体库",
  "repo_author": "你的名字",
  "repo_icon": "https://example.com/icon.png",
  "fonts": [
    {
      "name": "霞鹜文楷",
      "package": "https://example.com/packages/LXGWWenKai.zip",
      "preview": "https://example.com/previews/LXGWWenKai-preview.ttf"
    },
    {
      "name": "旧格式示例",
      "url": "https://example.com/fonts/Example-SFUI.ttf",
      "format": "truetype",
      "preview": "https://example.com/previews/Example-preview.ttf",
      "pingfang": "https://example.com/fonts/Example-PingFangUI.ttc"
    }
  ]
}
```

- `repo_name` 是源的名字，`repo_author` 是作者名，`repo_icon` 是图标地址（可不填）。
- `fonts` 里一款字体一条，两种格式二选一：
  - **字体包（推荐，1.4.0 起）**：填 `package`，一款字体一个 zip 下载地址。包里固定 4 个文件：`manifest.json`（包说明，含 id、显示名、各文件 sha256）、`SFUI.ttf`（英文/数字槽）、`PingFangUI.ttc`（中文槽）、`preview.ttf`（预览小字体）。电脑预先拆好双槽位，用户下载解包直接整包应用，手机不再现转；中文和英文数字还能和别的字体包自由搭配。
  - **旧格式（兼容）**：填 `url`（主字体地址）+ `format: "truetype"`，`pingfang` 可填可不填。App 里会标注「旧格式 · 手机转换」，应用时手机现转双槽位。
- `preview` 是预览小字体地址，可不填；填了用户没下载整包/整字体就能先看到字体长什么样（单独加载，几十 KB 就够，只留字体名和几个示例字）。

### 2. sources.json：多个作者的总名单（可选）

手里有好几个作者源、想一个链接全加上，就再写一个 `sources.json`：

```json
{
  "sources": [
    {
      "name": "我的字体库",
      "author": "你的名字",
      "icon": "https://example.com/icon.png",
      "url": "https://example.com/fonts.json"
    }
  ]
}
```

一个作者一条，`url` 填他那个 `fonts.json` 的地址。只有一个源的话不用写这个，直接用 `fonts.json` 的地址就行。

### 字体文件有什么要求

- 字体包 zip 里只能有上面那 4 个文件，文件名固定，不要带目录、不要加密、不要用特殊压缩方式（普通 zip 的 deflate 就行）。`SFUI.ttf` 要处理成和系统原字体等长，`PingFangUI.ttc` 要含系统私有苹方名（112 face），`manifest.json` 里写清 id、显示名和各文件 sha256，App 解包时会逐个校验。
- 旧格式要用**处理好的 SFUI 等长字体**（内部名字是 SFUI、和系统原字体一样大），普通的 ttf 直接放进来用不了。
- 文件名建议用英文，比如 `LXGWWenKai.zip`，别带空格和中文，免得下载出错。
- 用户本地导入也一样：字体库里「本地导入字体包」只选一个 zip 就行；原始字体文件走「兼容模式」导入。

### 文件放哪

配置文件、字体、预览小字体和图标，都要放在能直接下载的地方，链接打开就是文件本身。最省事的是放 GitHub 仓库里，用 raw 直链（`https://raw.githubusercontent.com/你的账号/你的仓库/main/fonts.json` 这种）；自己的服务器也行，只要是 https 直链。

### 怎么投稿

把你的 `fonts.json` 地址（或者 `sources.json` 地址），通过 Issue 或 Pull Request 发到数据仓 [songguo-font-data](https://github.com/eleven-nex/songguo-font-data)，审核通过后加进云端字体库。不想等审核的，用户在 App 里点「本地添加作者源」粘贴地址也能直接用。

## 致谢

本项目基于开源项目 [lara](https://github.com/rooootdev/lara) 与 [lara-f2](https://github.com/Ping-2o/lara-f2) 精简修改：iOS 27 以下用 lara 的 DarkSword 链（漏洞作者 opa334），iOS 27 用 lara-f2 的链。遵循 **GNU AGPL-3.0** 许可开源，保留原项目出处。字体版权归各原作者所有。

---

<div align="center">
  <p>松果应用坞出品</p>
</div>
