# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  One Noted per PC: lists the old copies of Noted and what opens them, removes
  them, and updates an installed MCP server. The installed app runs it.

.DESCRIPTION
  A is the installed program's folder (<local>\Programs\Noted), P is
  <local>\Noted-app; <local> comes from the known-folder call.

  Every mode writes one JSON object to stdout (UTF-8, no BOM), nothing else,
  and exits 0. Any other exit or output is a failure.
    -List           changes nothing.
    -Move -Token h  points shortcuts and file associations at A's noted.exe and
                    removes Noted's own files from the old copies, if the list
                    still is the one with token h.
    -RefreshServer  replaces an installed MCP server with A's, if it answers
                    with a lower version.

.PARAMETER LocalAppData
  Tests only, as are the other roots below. The app passes none of them.
#>
[CmdletBinding()]
param(
  [switch]$List,
  [switch]$Move,
  [string]$Token,
  [switch]$RefreshServer,
  [string]$LocalAppData,
  [string]$Desktop,
  [string]$Programs,
  [string]$Taskbar,
  [string]$ClassesKey,
  [string[]]$SetupMutex,
  [string[]]$ClientConfig
)

# --- Roots -----------------------------------------------------------------

# Everything the script looks at. An empty value is the real one.
function New-OldRoots([string]$LocalAppData, [string]$Desktop, [string]$Programs, [string]$Taskbar, [string]$ClassesKey, [string[]]$SetupMutex, [string[]]$ClientConfig, [string]$Self) {
  if (-not $LocalAppData) { $LocalAppData = [Environment]::GetFolderPath('LocalApplicationData') }
  if (-not $LocalAppData) { throw 'Windows reports no local application data folder' }
  if (-not $Desktop) { $Desktop = [Environment]::GetFolderPath('DesktopDirectory') }
  if (-not $Programs) { $Programs = [Environment]::GetFolderPath('Programs') }
  if (-not $Taskbar) {
    $roaming = [Environment]::GetFolderPath('ApplicationData')
    if ($roaming) { $Taskbar = Join-Path $roaming 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar' }
  }
  $real = -not $ClassesKey -or $ClassesKey -eq 'Software\Classes'
  if (-not $ClassesKey) { $ClassesKey = 'Software\Classes' }
  if (-not $SetupMutex) {
    $name = 'Noted.Setup.6B0E2B52-6D0C-4C1B-9B1E-3A3C5D1F7A94'   # noted.iss's
    $SetupMutex = @($name, "Global\$name")
  }
  if (-not $ClientConfig) { $ClientConfig = @(Get-OldClientConfigs $LocalAppData) }
  $a = Join-Path (Join-Path $LocalAppData 'Programs') 'Noted'
  @{
    Local = $LocalAppData; Desktop = $Desktop; Programs = $Programs; Taskbar = $Taskbar
    ClassesKey = $ClassesKey; RealClasses = $real; Mutexes = $SetupMutex; Self = $Self; ClientConfigs = $ClientConfig
    A = $a; Exe = (Join-Path $a 'noted.exe'); P = (Join-Path $LocalAppData 'Noted-app')
  }
}

# The files register-mcp.ps1 registers the server in: Claude desktop's (the
# classic one and a packaged app's) and Claude Code's.
function Get-OldClientConfigs([string]$LocalAppData) {
  $desktop = 'claude_desktop_config.json'
  $roaming = [Environment]::GetFolderPath('ApplicationData')
  if ($roaming) { Join-Path $roaming "Claude\$desktop" }
  foreach ($p in @(Get-ChildItem -LiteralPath (Join-Path $LocalAppData 'Packages') -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue)) {
    Join-Path $p.FullName "LocalCache\Roaming\Claude\$desktop"
  }
  foreach ($dir in [Environment]::GetFolderPath('UserProfile'), $env:CLAUDE_CONFIG_DIR) {
    if ($dir) { Join-Path $dir '.claude.json' }
  }
}

# --- What earlier packages held ---------------------------------------------
# A's installed-files.txt names what the installed version is made of. These
# are the paths any earlier package could hold, made from the repository's
# history: every plugin in app\windows\flutter\generated_plugins.cmake, every
# asset and font of app\pubspec.yaml and of the packages' pubspecs, and what
# package-windows.ps1 and build-installer.ps1 add. A file at one of them goes
# only when its content is recognised too (Test-OldShipped).
function Get-OldFixedFiles {
  'noted.exe', 'noted_mcp.exe', 'noted_mcp.version', 'flutter_windows.dll',
  'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll',
  'register-mcp.ps1', 'mcp-install.ps1', 'install-shortcuts.ps1', 'old-copies.ps1',
  'README.txt', 'LICENSE', 'installed-files.txt', '.setup-complete', 'data\app.so', 'data\icudtl.dat'
  # Plugin DLLs.
  'dartjni.dll'
  foreach ($n in 'desktop_drop', 'file_selector_windows', 'flutter_secure_storage_windows', 'local_auth_windows', 'pasteboard', 'url_launcher_windows') { "${n}_plugin.dll" }
  # Assets.
  $assets = 'data\flutter_assets'
  foreach ($n in 'AssetManifest.bin', 'AssetManifest.json', 'FontManifest.json', 'NOTICES.Z', 'NativeAssetsManifest.json', 'version.json', 'pubspec.yaml',
    'fonts\MaterialIcons-Regular.otf', 'shaders\ink_sparkle.frag', 'shaders\stretch_effect.frag', 'assets\samples\getting-started.zip', 'assets\fonts\Inter\OFL.txt') { "$assets\$n" }
  foreach ($n in 'Bold', 'Medium', 'Regular', 'SemiBold') { "$assets\assets\fonts\Inter\Inter-$n.ttf" }
  $editor = "$assets\packages\appflowy_editor\assets"
  $svg = @{
    'images'                = 'case_sensitive check checkmark clear clear_highlight_color copy delete link point quote regex reset_text_color uncheck upload_image'
    'images\image_toolbar'  = 'align_center align_left align_right copy delete divider share'
    'images\selection_menu' = 'bulleted_list checkbox h1 h2 h3 image number quote text'
    'images\toolbar'        = 'bold bulleted_list center code divider h1 h2 h3 highlight_color italic left link numbered_list quote right strikethrough text text_color text_direction_auto text_direction_ltr text_direction_rtl underline'
    'mobile\toolbar_icons'  = 'bold bulleted_list checkbox close code color divider h1 h2 h3 heading italic link list numbered_list quote setting strikethrough text_decoration underline'
  }
  foreach ($folder in $svg.Keys) { foreach ($n in $svg[$folder] -split ' ') { "$editor\$folder\$n.svg" } }
  foreach ($n in 'AMS-Regular', 'Caligraphic-Bold', 'Caligraphic-Regular', 'Fraktur-Bold', 'Fraktur-Regular', 'Main-Bold', 'Main-BoldItalic', 'Main-Italic', 'Main-Regular',
    'Math-BoldItalic', 'Math-Italic', 'SansSerif-Bold', 'SansSerif-Italic', 'SansSerif-Regular', 'Script-Regular', 'Size1-Regular', 'Size2-Regular', 'Size3-Regular', 'Size4-Regular', 'Typewriter-Regular') {
    "$assets\packages\flutter_math_fork\lib\katex_fonts\fonts\KaTeX_$n.ttf"
  }
}

# SHA-256 of the shipped files whose bytes are fixed, each version in this
# repository's history (all branches, 2027-01-01). Text files have two hashes,
# with LF and with CRLF line endings. A file equal to A's file at the same path
# is shipped too, so the versions that ship with A need no line here. Made by
# hashing each distinct blob at the path in every commit, and the packages as
# pubspec.lock's history names them.
function Get-OldShippedHashes {
  # install-shortcuts.ps1, register-mcp.ps1, mcp-install.ps1, old-copies.ps1
  # and LICENSE.
  -split @'
  197a71aca18434caeda9c2e4d0a76ab99011f5560bdc0f40268e44f9156160a1 542ae37631639993d07cb979f8c6f31ad8f2bd8b40b9e7edc3f2c8dd379586c3
  4121043c6161bdd6838b646a20492ecdaef0243b34357cd70001b8ec80d3a907 899bf14c760abc3be6898f885bb2d3a892669e6e669ee232e0d2e69c62d4ec9f
  760fbf9e3afb6a856847f5bede00dc7e089631b7452d1503679031e3fa2672d1 f16492ce1bc96ef46a40e142d9ec25578f49ec68fb82d26b72a8b2d5435ce47e
  0e3796a0a3d2e4ff88a194b387893ff60af1c5268311b4bb142dc5157bb0a40a 92ce3a3b428bfccf45875df2407a14e47b63b572d1353f3eadf948d25489491c
  65bd2ab7f5a258c46814039e7a9f4e8720a58c12318bbc5e5f65784519e50178 b5d5ce6677bee428d05543f535b414ea33fe9bc843e804d090d7172b9ae067a5
  0c2b8dfd440863d7c49d9898dfa724866eafcdb11dbbd5b37d89d292b5a2ebd9 c4c6a1fc4c4173de273864c22cc7009b835988399a596408d97dd4a45b30e8c1
  3944a707bd0b4f80511789321f4dfaa0a7925443f1e5a12a86198b15312dfa57 e7255e7585c2ecf598865c37edf4ae5a80fec285a64f01899d8015cbf202a632
  855d639d6fb1b91d658a9550341bfa302fcc2a974d1d673112a6685fd5705a11 92a6da6d0a25f1d6795c58398a8a0f4da3a5645b65c80a317fd208707c95c20c
  1f7bcaa2477c4520119eb260b13040aa2bd2e8b9cb6626311feaca4c893e26c0 9c10ae0d4d017447735346b8e5475ef5d177d85a053e370411115cdbc957f40a
  84eb3144778a653382e4d0b1325e01e64ffe361de3c78e34a3abf8e758a3ba12 46c4cb5245805935170123cda0a2d72f02b91e75472d8d243970c858cfe03d3c
  a0b53b2ea02e8b1628a8248de07ace0bb7a24a696d67d5d2b8b860cf6e384d88 e23e56d8ba6205f7292b20a102355ff6e9bf0f44ba203bbcab6b66fd2e3f219b
  a4ac725a08d9b9a572a7ec9b6db1947cbaeee2305b7e6c34fd2fb5779b1d7994 8858a6c431d817e31d2d0fe11b0f9da730e0c6420bef39bc1cf4feb4dec1e229
  88fefc539d19583b433a7852048d60bb8ae571954c65fbf3df18d95cc5c8afdd a32f4ff2d332dfb889880f501afc3a3eee5fc4ebc02f1ebee9f8377f29b27a0f
  8436b636438e250e16c095d069dfbaa0a82902d2288d22f3e2976632995b6af3 b7e83c16a28924b38fa6c8ddaa8bbc6b54ca785c69ea86b3b57819bee2a50116
  44ee7ffbf508e46a141622eb7e505a7fa53b5eab0c624d212e17c893a83a169a 4fa14511653ce619422b15dc9f7763932e6b8ccd4de41eb97185339cbfe99a15
  6f1bd1a3875006316562c7bf3fa80c99cb14c44dab50910d24d981a3ca306747 303ae90ade150a9582118b4902e07d1070be358ce3f8e0fb992b540394f5529b
  d804490d6cae08c206bc363a8a0ab1ff44309582551af9e388300b7c5edd1797 3439b08338602197676312cfa64edbe4fe8cc736bb3dfa4a0a976fe36f4c8207
  69328d4f72f10992a66ee3b5b43afbd26e967775ab3f4318de610ed3f5b6ac67 d95ca51b006b92e26ef43a7e1d839f8f4cd3b2babda31365a4b2f902f9fc07c3
  9f3e00dccd11fb6232257fdad911c641db5867a1a6c52e4b4e87bcb62c337d93 421e6e4ef236db4f899ed8a67a54ef19c9383ba5a678ec64cb266d7a63254378
  8969e085bd914ab66e6f06c81aac1cf57b062a03e6ede8141d09b6cc3b2da89d ffaf57d1cfd3bdca87a2197dee8dbfe541f8187b6ccc59c18f8cf1478959720b
  35c814a764ab6e6310375f60241cbeb01cd91e72b26bcada0bbed1700ddf720f 41f879aef7a73eb38215573188bf1c8827f80efe93d24fe0fa8317c6ce3b7548
  dae8989a403e7007626622c851f2848d96e43eb63e7b4f2f0992ccc941c1937a 8486fe42be8d2786cef154d37327437fceed86b3c8a1f2181827e685ca4fd762
  03d813c8116970e2f0f5a6b44c8ca3891b4a75aef91202cc0249ac34477c8487 2aaebf39d0a4d346343ff6b5071f6e7c43e5e40b02d2e6df42020b267ba20c13
  8905a82f5fcd0de3bf3951dca36bdad9527a8b1943248c210b48276bb4156580 8631efe420289a37c5cb2e71808ffb131fd60d6bb3376c39ad3579a4210533bf
  f00e10099904b92da97d45087b7e29d318d4d3637edf446d1a1ea12487fc9dc9 9f8aebef02e7a8885fd0c4bcddf30af0c30596e4fb1f40aaaf11110a77777b2a
  c181ca909c30d7777ba48dc7d2e95b5b08d71e5bf25629722df1828de16d9e61 9cb0636fc2c5de3cc36a610e0ab575b00fec1ab077354d0a81f205b88feec66f
  086969b6647527dbb18c3b0ff03842d7e6ae209cb566f2abdb30de3b375f5e8a 29d82e9bf0beb5ceece981535741712a8bf9797e21ef65d1773445ef7941b90d
  bb301178debfccbade492aabdcecd7ee42900e96f1ca3b10f0dce79d9951590f e089ab1202d93f6a8fd0219409ab6019e26f72146f1d31df2b6de1c6bee4e9dc
  b4989e8240762436313f2eff99f85a0abcf347039f5b9c9c6b40cb71a0b7698e 2c48de702651228c00b99037532969f77665e0127707407a4443b7db7c01c007
  10fb016600258ae9f7232909ef86c8d9224efb9acc2f3457f0a7298a21df903e 966e32e791fab93252df7eafc576c8f13de5832a7afe2b400b52935f5992711e
  9772e19923885a5f881d8a9dd0b0a848e6261488a006f31cbc26377345ca4758 9034ff5ac7fc02f9aed516fb61ca84486210eb2ff8c80312dc7723acc79b3110
  5eb26b557e1b0e6f407ade671bb3ac55cd4ed17f9d4055c69d7a549794529b7c baeb434fd709da7f0658b3cb6a6ed55b46fe35d356015160597df133518b5806
  b3ac39ebf7403f5beaf51eb6f4c85fc9df9d802970510895c18741e6ffe461d6 149d92c0ee2c96180d68e36756b6e11cd033a9083d314fe41ac65641e63a4076
  0d8e4050173b3799ed0f6cb072d14f42fb77d686010369e16ee5a61b60e625a6 de74bd703c033c1c65b901043e04cb4e62a3db480615a49b8e855445eaac68a4
  691f5696c435591360cf0ec03101e525ceafcf8832b6a4a9bf706d5f140d803a 3cd69088b558a56ccc20d31e0ea8fdcf9c6d9b9247e247e0c4eb9c6af88531a2
  fe828f33527d3da4536e34167bf6f0f909d1afbc9fd1e412a47bf82004f9c755 c4bae3663a3a29878a92b8e658d29f388f172cb31dcf55d5064e7d054fb27c2a
  f55913f725bb5b67aa3be7908fa7f2c9aa16e7bdaa7d5cb26e4c424ac8700b64 69ce5f1c65797456d808cabdc2574c2bdb3867748b7011570dde975956334b6e
  6184b036ce6a923f4f6045bafb7427c4134e20ec6620c7a53f2f8d56aed7142f fd1315f9a9c1eeb6b6b6458b2d6db520fd86310242602962f9aab82f1deb3a70
  827b4397d97773c92477e38cc3858f5f89dd48fae6d6cce979ba129b414ebc39 73ccab9412053b3b4d1df5d7439a0eafd9e8e9a2f80a28f4660fcd58597caa7b
  3f9fc7ae03a13efe2504209b1f3773792e817b2e208f58b0147bd2358229cf53 ac3b2522dd3441acf62b187c1292882a7c8603cd8c00f61379679dda6f8a78b7
  5a5fd1b0b1228ea68e05b9d7f3acc73bdbb3efe05f5b7d699f8e9e4400d5c2a6 b08bafacba8418be9abe5559f05b9117eb0fe4fc91528dc5f3b6c12c61a61ced
  7248daaf7e2e335e26a80dad6b9cde85746bdc8944057704d27c73706e6f3817 eaef720a5790553ac8636f83a70ed7a3a017b31af116a3967df61c5776949752
  e04e2f7ee4d56092a34c1d3e13c84d7c02f27586629e27f60a1de5aa3a849d39 812d92835bb2802635a1108b525d857877847e4e035979476c7e707c8539923a
  e54de0f0934f90aa6473f344195d6c06b569dc42649e41cce7a88d8773da8d12 28b80d697ae9bb85e4384cbd3217a8797558f334047ff611c8defeb52bc3899f
  9d785ff1964683a6380e8d572c8bd199b369cfae60bd28a51302fb4cd9920c33 a86d26ae72c8b7837011b9c525129e2be99140e84371c1493d6083d469861f36
  bf014231cd5e9460a9e49383c0d859ccfa5493b6e72f044687123ea602d0b3b1 fc596431ea28d50374487bbb7162817c395765e19d0fd9deabaca21c8171e83a
  6e37d7e8c38a8edf0b878fe182fe975109595de425e6910b9a32f9c4010533cf a29657b5f6f6e5cc792386854c0e2aa286c3c54c61e578fc418ba51b15715164
  1f637b775aab4460604bb18d05100e0312ffd612c4e12fe0285a84b651abd8dd 4c31f583f39c3e729b93565851a8372c055d8748b09923edf0e065dc911aeee7
  bcab3f2c406327fb258a5430c03d9034015860ef380221f003eaacc31beffaf9 03601e6e65c7d2188d65cfa1f1e7e81b4e4d1f28d317d50e4c6c469fa8eea001
  5e88be8d1632bb9001c2cb9b4a37bb6d73e42afaaaed78a694bf3d1395dfafc7 45c5c77bd3ed8251afab9d38da2aa340f91d428f7068e91de33675ceeb843cee
  cde8b3972027cdeb3721cd59df666c70f83cfe8c511340b8b062a8e26933cf20 3323bafca2411a649826c9ea92e92148968ec9c18c1542d5051cd9397866f4ca
  1fe0f6f6ae2e3fee1db7ffae27beb099d58498cd915f9f20b2f0c3b327c5533e 9f871bb304d128eeeeba03de34da0428e800af23b56d8ca20c06dbbacc743a05
  6912f7674dbdaa25c43c0001a2053215f4ff9ca92d966de5e6dff5e5f1567ee5 c33028b596f5cb27ea933e58b2096d0fe70e5cb03fbc04054b1a5680011895a4
  3f3d9e0024b1921b067d6f7f88deb4a60cbe7a78e76c64e3f1d7fc3b779b9d04 9221c2f936159b8446d329249fb4c0f25be510f447383a0f13336ac7985668a3
  122b08336d732ad7a0d58cdab16d29423499bf4abc5d0b9806c71a99e575a99b 367ef6484b1fc42d585e30e88c719d89057f02ded51a00cd800e48e33c65f8ce
  4a84a4ef193c9575941d40bcb6e6f8655392b48046313feb2825b15e3f2c1650 55245ef32af4b22c331b03c740245df5c027fccc6c9663bdc6a686f7a8015009
  5696bb881171a52cae8e7d9ecf4b479482a9d20b30c4ac0125016d8c7d0786e4 662d92b764398585e410ec1fbe3d095a461c752632f119e732d6d6abdea5ef9b
  76a9d8b76155db1861ba1039a1c55ccd0e9f2ef4501ae92cbe420b0f36baa0ae 907433e1de62e92f28ee9c5fc9b71759f1c28f02e1789306f89764f9ba8e389a
  ab549c9061339acf1668b73ce91783c0a8bd71b79b90fe1c310e90a7e748027a b0ea717175a002f5e3c50baeeb152328dc502a7e64c11ee99c5dee2320177996
  c690ae5ec01a20de529d858e78eb328e00c4ea42fc86f3143947a3b58ddb2521 dac263f92d0247542877a8f8d7dddf2112cf0ff1d8900a54474d3d0609133b18
  dbaa3802bb0ca6d6cf9fb7705435ecc976b429583ac8fec970428e33645cc57d eda537e3ff500d549e2a5f1442fc6857bfbcbbeb78f6ff4494f3d488d3eb3362
'@
  # app\pubspec.yaml, which the Flutter tool copies as it is.
  -split @'
  09ef5486a467957f290e7f661e9b06ea43f3774ecf4ed74584d7ab8310a9bb28 0c0f5f7c2c04646c7921b93a963283ff942b1430514f9589ca59e3166c26eaf7
  0c7941855dc98a06ed8464ca696d6e9036cb4189a55c2c6f1c92e3d6be10b896 0e346d185973998d2bfdf746227633d793026e521900175d6c954203ddcbea2b
  107d8f76ec039d8fdee4eebada8748cf7d0604e6f6c8937a19f4c90ad9f3503d 134f6ebc8fa06a509acb4ebb6a7e802e696e3e093183ab78902cca5c83f9d90b
  15d82edfa924b6d992df236b77152d023c31d39624e2a064f58b09cc979e1e8f 177b2b8636705450d107130ee33ce08c931facda89987142c0da28ea5075a0a2
  1a00c09910a13550fd4a06dcf37d6821f17b1acc7ad2db98cf571cce8bb62a46 1e0fc64f68c5afae46a897c3a94f74a8781a5f1333947bc7ee5221942cd57cfc
  1ea8eb635f6bda21f58381ba72b49b6b015f3e0367982c44a31ba639276e552b 20b352e5cc296fd46c627a7d5624b4d2e9ee3995ac2ef51b9edca1c42cbd20ac
  224eaaf7d25d1668dc33a016c3c27845974e5e764149d24ccb1eb94889b9e419 25210d189a36dc4a0119537c0e81e48ec64263ad616d835e54c0d7ff508cfa2d
  2cc93bf6f54a619ea80a7f1a587847e72e86cc596d5b472cb8e4e889b964353c 2cd15e56bb195fe8fb15ef2e9fc2cdfb51bd5c7d53821d8a909e8e99d54a3c5e
  309c0b7c299764e8fe318a26b99bffb22c1887dcf6b44701a944670d856abb27 32c740e14b94e9a10d2d339693254bb59e40b096ba14c208f8a306b19d551f49
  340ac3d543eaa1033b97ebad1679022e49185cfaef45c41863e8bd2001316ab3 349d1598c7c64ed3c15ba575756eb21cf6e29abe90859c9db95e17b5ce4fcc0b
  35b81399c3c4e51f3aec41b9ad61b66cca43d520ebef793941fb4d33a546d5b7 36f9ec03e3c5a5c21b0038b2a87d5831db1f1e1c5d2bfdcb279f972ddcb3e63e
  3d79ee9a7a933dc926c544489d4bcb0859e8b4c31da149de207f183aa8abec7d 3ec8df36137039916a1b54cde52ce21bbfc427499b1d5e5587fbe0f31eab3dd7
  432f5f36acd246917a11a92fb22d471e401a5a9c95e458eb667b62efd4617f9a 45947b98a8e06f610b12d29f035a3f76efe598967a8fe4a48f07171242942559
  462e1e7f4ef5e1f8081a13597da8d71691552679275bbc5bcefefbec3a8e3bf0 4a40ac98e7932ec8a8210b5f57e4c1136a556bf5e76fd94ff61d10b2c4bb3dc8
  51567f58a39dfa052551aaf157c16f73bd69aa1c658c747ccbe7018a871ac879 54ad71e34f88b5813ad08367e924a5df1e38d87d29e9fe9bfcbbb31e5b98f50e
  56cec2f83848ac35fae311dfee49e297c2612470e9fc1b6888fc4ed4f550cb2b 5a7856f8b534520b258048cd3d989b60c7c711c27c66133b41eeb040b7a35396
  5ac1979276e9bd867bdb5779bea7c38920b092475cbe3e3c8b7774b2b0564ad7 5e33b76a23bc8a68a080352e06cfe31b854b84e482d5eb6dfbfe61bc732fe420
  60f85242d39f5de04b8cc4a30f8bf6877749770c68cc931447529ad1391f6333 615e6045bcbc1bddef223f7c0a05c69598750698fe0cfcb653d6efe618139a7f
  61cd6cb24d6baf1500ad3a4a0daae94f2d3b5684b23717430a2f09725fb3c17b 63ec3e8933f4e84c987ceba91a1a72b6a63e71fccbb2c5ecdf6a0d598613ab3f
  66a2a2bd1af6403daed7a60195e74d5397a37b6703cfb2eb21b70aa8ba9ba3b7 68ea8642a847a00f8c9e89604a1aa26e4891c7434deefeba0a8bb563e6a2f9c2
  6db58c48734d644a0b495750193881005d933d75e9517fd5b3950fbaabd78c26 6eb347bb33ea1457a2c541ac9a70964a1a2ea00e03fc6ed38fe241776fe9ac87
  6f156634ba10e213b80677b066ffa6e46e301a9d3b6d4ce9381059dd3df376bc 722aaea6dd18aaa15b7ef7c1f22ac4500245dad9c1d2fa02ea2671dd23895e66
  72645c7321a481d5fc5533324fa08f4d71f0df2d05ffaead1c797941d9ce53a4 73a4efddca3aacf46f6d0381277820aeb545e9318282d32b88efdc0bd584fa9d
  73fba9afd89c9b641ffdab1cca313a1488687ef5029de4dc6dade54af6c20864 75ebcf5fbd321561c2791d702217e541f09d038596dbe82c6fcebca3f5beaaf1
  77ec67949bea6809eaa42542a86ded45160cb605ffb34f4454ff995ea8459f76 7b8f41124ca00cc181a32e1d51518de534b3061d7d23ae4b42b55bb332edae53
  7df170a7bb387d1d1e9c372cd84b2339edea8b006f7b41bccabcea588bbd80a1 7e0652a0a4b32b03e53efac8bfaef9f7eec3630cb64a107bfe8b47965563b886
  81872624f0bbe20ef5430a65188aaa2b5231b862744ba376dc839b9c64eb6fbd 83100de7ce44ce5ef7150ee677a7b9a3ddde672904ca670acb8af76212d01a3e
  840bd23c39c199b77623cefd683fe26b1ffae6c932fdbd353a3964f8bd7b5270 8476643310c8739ed7fe503232f45121c42a56928b2ed2b859f372fc445fdde2
  85cbb164971368987e023cfeff9ef02ee79e179cd34d4c129f038c5b83ace89b 871896bef7611a81e68e1d864ff988828410dbbb96255bfa88d9ef09b3fd9900
  89e5e8d47d4692199d0a1eed7607bf2040582939e9ea104b18e5838c8194a178 8d02cb6cf6a555c3df6620c5bde7bd4af595884c6ec42e972d82ba7b5d128c57
  92c073ee706aee9edc4d871843763573285d4b8ed2f92f5f00e650b7900edb27 932ae90b8e9ff6ebce0af763fc76fc58a571197ad8c687ef51714830602c51cd
  943c72522b4d0b320623f4aa6721d0c8853d5bbd164a35864dac7569c7a97d8c 95ef8a6531501df6d48c4c9f011c7ac11d2157378b9a73d8587aa0c2fc98c278
  979c38163532429ad9a1fa6969346ecfcc5ba0e5f1b66160a999a9a3c57b02de 989151e757a61320728b1ff49aec300015558147d6f1dbedc6199836bd198043
  99a932afc678db4760b6fc69321905a662643527372aeed421a08cfa407cc8d0 9b4f7ad2fe16735cb525048936072d3ee6b8eb1ecc436dc28535be426e32ccd9
  a0e9ed2f8f2271ad9fb05ac0f3cfe16b55afa801e72e0b69749167dc5cbdd7eb a1a6348d987d62d51840150d5847dd3319a639d4ffcf7041afd11b43e23ed47b
  a1d9ad27730b8e938d369a2b89694469d5a469aaac59d4bce95fdee5f7e6109a a1f60252de0562fb471d48a3050dbe8153b05cd66f148e8067f32c2de9bb068c
  a43adeb57d4e822b3482a0ea9eda62588e82ac3c7e8783563c1cc98cafa1e7b2 ad30e318a4205a868317d413bcad9d48b4114513128231cd4e0c981d91636b05
  ae4d95762bcb53ebf1ad5e9ddb80ad5519ab2400e836fcad328345a76c0ff05b b1906518bd328a768d29453934495d144b9ffdf76bde532a3ee834a868d9a937
  b1de8a1cd0c61016187df49b8eb2e48b4a6088a1b5fb98d25452a9323c1107c2 b7f377491f3de4526b5ba7d17b0fd8ffd9ffe84048cde77b8fd7a42844f41e13
  b80749155effdd2ea38e7cd6d3ad87f352c1bfe538c07c3fab6985a8f2f41d9b bd977154d464fdaa2cabae7d014eeb73f903a4dac33ced14da7e69f75d153809
  bf69bb40fcd9a1b7076e21977c6c72fcf1f4cec999607ba4c1a92ef7254e43bb c2634d72a12127875b0a2badae3fd16b926d73fa6cb7a1bc5dc2e9ea4fdc4715
  c47d4b1e5bd1136e33a8afc3c30532222737b0e1b05f2f9fb874a36db94f10cd c662c5608dd7ffd19631ca5874bc4e7f2c6da331ea20aef7d2ede581b773a063
  c715553e00256ee1ecc25453adb885893736efef0a9f83975fa2657e3f9a44a1 c8a82b28baec7080a4b6bc113572925e8d26bb6f9fbfedc5dc19cbe6fb1b4d62
  cb35b6cb054b5daaf339ea30152ba3f37fbdbbb88bd6c8ebd76140e976d546e8 cf08a2db18df857597da4480307129def1f592c5cb43991bcfb0706cc724054e
  daf57fb66394866fe5f1a172e3ecd41e3b7a6e4b66356e06c325b9a8ad90ee11 dc442cb5683d2bdc54f386bbce47370d705596023dd4ef6ce8864a0479d9a8fe
  dfb448866753d82f22779999537c9da3e0fa2d6fac1b89287d8c51f1a8f473b0 e04228d60d9b7fb099eef97e4fa89f87e2813e466e06638b8f04f51605d61eb9
  e5af0c918e8d59f9e859ebfcfd4733255599143607a49a080a8732395f7b216d e5d2255607eb8a34ffd9ea14e17b9693667a40e5bd6dcae7e48b6c31dfe08542
  e733d3d06084b8d811a591a2c8e0ff3592e4a64105b81efabba3d800ea1e2d73 e8c5601990797f3f700450c27cb8f32d04f38159cbce9af8eee5b7c22929fc17
  eba8bf5c55f8880cab1a6822a7a4eb265ae93d4da4ccad30cce3e75c75a29567 ebf367476e8f8764f80d224456bb57334c9d24b9389568f1b4ec42c25c192d18
  f0aa0a4f66f46d244a44d7c8a062c4cfde7cc209d0575d00fb4bbc4ef03d8bad f45b77dad661f4366e1b67a81d76280a5a581ab54989fa14a0014c2bf845d223
  f5bbd06cb0f7fe7bbba0a7f3f972e9c2cb55d18776ed5f761d1647d058c8528a fe7a0cf34d1ae199ee30628d01b2161b5d9a946e60f46d2b2db2a600a45fb41c
'@
  # getting-started.zip, the Inter fonts and OFL.txt.
  -split @'
  262481e844521b326f5ecd053e59b98c8b2da78c8ee1bdbb6e8174305e54935a 288316099b1e0a47a4716d159098005eef7c0066921f34e3200393dbdb01947f
  40d692fce188e4471e2b3cba937be967878f631ad3ebbbdcd587687c7ebe0c82 78a843fade9d4612a5567302fb595b56976eb5fcebf4fea5a5912d638bafcde3
  9009a0a7d5f93634ab1d4334822e43a5f787b24a2e726c861c96fe8878d1d1a2 97ad806f526e41546d46365bb3a393145f75b7b1568913db74549ad8b8dba872
  99c1bd1d586e3931a43c2092d3839299096f111e50f6e2021de75d95cd62e402 9ee124ada537a0f2b5f3ce33e0fb39dc1222c72e8c820da5aa9e238a23501f50
  a681585dad05e4c45b90c7e25cbf06c30a00f809af1633521a2e725731569c3a b3195af0fb14368d1b3b10fb9d3fe503b7163ea083859d2ee553bc74da07c320
'@
  # The editor's SVGs: appflowy_editor at commit 01eccc6, 6.2.0 from pub.dev and
  # packages\third_party\appflowy_editor, which hold the same ones.
  -split @'
  026b8b7612b1b0052d21130234ebd3572ff0ff0c0e535a87e2f5f7e8275bffc6 047c391e837da02da1321be31b7759025b9f82202a55d5db02a698a47d6b0747
  05b3e75ed1cdc5952dca1fae4919ad366472120f11f0509e396c9bb8209b760c 0707385f456f0fa6e84a96ccbbf62102369f5a296061bd3d74068efa30c27a0c
  0889d934220846a9baa1e4ca699c1a74ea9cb7164be30d8a2769a14f406b88d8 0ad939ebef002969771d385dfa7943c8c28b924dd1c7323f2d5638a4aa407920
  0c0bfb319abb3c28f1597f48cd0440f3c1afe69de689817b5ea222f198b74923 0e7cd1576d84609d1d538af04e6f1890ee49cc86caa22600aa37e53356dbf400
  0f26281aa4f5c7a952c1880fea83c2c31be28811b39d01ef60113a04229dd3b8 0fdb29d78a42ab85f8978d624b128dabca6aba95c1702f4510e7747e776458f7
  0fe430e456df97e964501ecb3c6d86eff7e706c0655330ace5bbe49f5a8055bd 11b68a64fa6ace18a58e1ebf3abd9428327f445c464fd310a8edbc5fa4eaec07
  14279e68d240a53ad880d76b64369af0bae05a16cf4cd0aeb46b52b72403c3bd 14dff86cbeaba9d975959446247d0e6c4427481b76054b2570a7748bc7045bdd
  15e8d1582d10cd63ede185788ae7f1bd299be5cc92c15a3af49e3d7fcd83183d 16efa292bd09c7dab6f4ade04368bd7baf67a9e87ebbf85604f4084e9a6fcf2f
  188469e4cece40accee812439f75ce1985ffa6567468b3a3fab96262792b4261 18f7a683de3da365761be4333a610fdc585267f64ac67c0c956984c8284a98af
  1b35d92523ffcc3ad6b7f8c435d8f1aaeaed3acc69d19c1b399b44c962731f6f 1bdef8f4e56edc7cac05e504033da187a5a7c6c0806af414d090ee2669d47740
  1d054b787c8cf18c2245639385b2609d18bc3f72e8de4c5639e22f07eeea9095 1e947ddc5a4d5516adca0d613e6a078a4a857003fefe265be67b7dfffbfa5af8
  1efefcb5f8f7ac37d06499a4c505455f79c2b33ad299edef06e157dbdc993831 1ff29c01797d04f8dff47a027a75146aa3c484bc02d41b5ccd44bd9577100e1e
  21b6785123cede9813c6f6ec45bccab42745228dc3bb280a2bb30fc4998624d4 22098277c3db14cc492cf4d0f4bcfcb79f8d32fa9a1390747f3cbddfcdaa4d52
  2564544dea5e3a8cf053a18f67a5dcaff917b5d77749d28f9783d9913e2dd0d5 26169bfc7734a873d9f40aedb3036b6e97855416ae34ddfb554ddfa2ff5e0a6c
  280767df7d37c3ffa100f83ef37836e20f5ddc1df4ebfaf09e31017323911ae7 2c5d6df6b06943aa646f9a8beaf8cc4821590475736243da051f381ac5c3cd0b
  2d31419def486f27893cf01fabc524e912a9cb6fde8c2ecc897b2c343220f891 2eb87ac267fc575602ac55132230ccd07ba137c0187abba0e53864ff4bed0b9c
  2f89380a07ca7304345e7268ec97776d76f7a4f2298492eae180a5e2bbe6cc53 2fd409b362ae89c9db87f1841bdc7eb6ace1d333269549f79a608bf0640bccdc
  329c7e25f9be49bd43bc797aa6058bfb1b83b743ced60fc1990fdee4db620f3e 345858a03563828f3187937e2e5834143ec181c112d8b00f39c7316ae036e7c1
  391b1a671dd83cfe0059fec71a5dc39ac68dec27abd73e9ef5849c1dd6da35e3 3e50f033024927a476445539e424c5ef882c1b5f7b8169e57526b7a5916b9530
  43065cc8e714ddbefc74b21f2f6975f3dbdddc4cacc6c0bf9cc5c4d5947e6cc6 43fa29a35b81d59e9393ae33ebef3c8966d51eec36c754da9a85c574fd8e7a26
  452fc512ae657a33e43800da60d73bd7fa308b7f2bdc8eed3d270a9ee44ce9c4 4bae91ba54572786801a2cace803e79153bb1b15c9d750ef449f591467aed883
  5354f6ad548c42750729336423af3faf1e3445d1073033c31ae59fde8a4fa525 556b80b4c2936c215d636ff7370ed9d30e86b5938c73c689754632779a902d5d
  5a32f02435c6c12cdc0fa7ca0929743527fc7cdafa9925917d1504f54ca62adc 5be278f5965f320ac720c675390dfaf1be8dc4279afb4c0b829a790252344450
  5c16e1be46176964d787d9a6522cfae06c838f0518ee52f3a6c4aa30dc1b2e82 5c7aeea0b314bf1c81b1cc9d907030d188432865e35c0bd0d6c29c31924d1aae
  6256a366415e3a9c348cee8ca86d9cd241a366d511feaa2117b255c8fc855a31 6c302e6f7638deb58c104f4ed28e3dc0cbbfab8eb3883f31f7f36d67ab576e0d
  6ca413e43823037a2051d03d6c82b2c4d36862461b4166d0cf40b88a25a8e798 6e674ca85295e9ecbaa80747939f81262a7fc0980590fb527944d561b531cc57
  71eae668f0b5dd08fe7667adad09f925a2e0d9c38257e0bee0f8739c6f500c82 722bee74fc9455b201c2e0cd5308660995756f4aa287e8d595b8c19159042bf2
  780d0b2f10583d5f4b4d1ea6a4d9ff6370a3d3ad95fb2e37c6fa4b80bffd4d86 78df1aebbcab57e0c85726ee5f82e3f110cb8304fa706ca7aa26d00b5d24ea68
  804ed8ea918a2feadd49f9768621fc34125b91430eec3f01907cda9429ed816b 80c7d391ebb2d64ccbccb7f9747f3c62f55ee43cee877f9eb81c36278211b9cc
  81e49b59a3221aa757f8f246ab3a9c3473111f54ce7eca5b23036ed602ff9252 845f5efb1a5086c18fb4dd2ebef47b7217caa524b411beb7b536841db6d424cd
  85180f20e3a339f6ae8f2c35d981cae97577da2c8af9b3598ae77d7ce3d4f20b 864ef767d4c032554175ee045bf9ac292e6a298c233de028e7faa8c2bd931264
  8657289d4cf255e7ab331056815c2f47b163996cb8d3a95ab258e1b55cb09a5b 86d2fb1476281d96a49f5442d56654801648a4b55844dc87d3d3b90b9b4554ff
  86ead1486e180e2546d9b94a9814bd752d3fb183ef4facb7bfc3eb06a00ee31c 8a7baef624a0d89312e5668e69f21e65b80876fe1db226c4ab94d715a42d112d
  8b56307b5848f2b57d19317b4fced3197a0eae54f4b2b7d0a092d0252403debe 90d2d400b13f16b0f2ca4a81b4b187b4328be6df392f193306f9c32228d48a20
  95efdc50bcedb432b136e70e14022c6c290bf28556e8942eb111a598b5393e80 96db41304497e677cdc3a3dd05bcba6afda08e7fb2bf98a1312b139668b29cb7
  972a1dc3d501bc6212637a415165102ee872afb16952eeb81dc40990268d1c9d 98433df03fb6ce1e28b327ba85fba353b273f61db5184af80977dfbdcb337d46
  9b88baab3830db84ca55a4333f611bb38eaa7b14a8f25c8c102c0cb78b786c6e 9cc3b67b3663975f0464e2007a058adac84340b6f8cf64261d37e6e37295cea7
  9e66b35ed2381e46d6d6ceb9c271c8d3de48107ecfd79dbcb411e4c3038f2037 9e98648fa107d334e9eee6d19817fddf1cc7ce59dd496ca97a09904b1812b16f
  a2766977be80f3311fc0b70fbf06ccc52fc690e3532977a542e432ed06ca3ee4 a2c6c4d5f4374c7f7424d5a6f4b945878c00b5f13b67f305e2c897b97d4fa2b1
  a43bea609e5d416406154cff3f802a6c9f9df01ac98330d5df3c2dead8c23807 a47a304b4cf9d8a48f3d8d1f89b45f91904632512b9a058067dbd7419e3d6d4c
  ab2e849a7b32ea6ef00f9255e51b5cf7704a782921383adbbfb2bd7511f34ec5 b15d2d98575f08f74c82f70ce4144c69f9e9f04e638f6a6f8bc0d4e2b66491f0
  b1dfbedfcbac8963888e7b7629d294b8e996b1bfaadf4da30d06a18c90f59e06 b1e306f7fef529dda18bc12280aee5f9e911930cb574ed921b3255293bba4a15
  b2c5dca5808025efdcacefca6510176410cce992fa0f4a8c96d9c9813f992b5d b4a9803b93ef46cb767b8ffca21964f539e856e3613405e0fda6454f5f4045ea
  b8db190d97eed5167bf05759032e90e73a9ef5137a725e4adc322b4c71efccd8 b94edc68b0bddc1cce7752c0fece80b2bc296c1b75cfb0325a34851b46771d1c
  ba872dd42e2dcac56d019286e871a7f602fd9491ddced6bdf1c884bc82852731 bc19220c8b9d0b5a611e8395b7e6edf3f5396e7b48639741a1aa7e5eacfe9e14
  c0334f5f948dea113104df98f4039bcc03ee7f2f1912a4acd3800012209a0755 c059d2d280619a20e559839fdcf946a2fa596de7aafc32417ef101dfef4f97da
  c124d06aa403d29288843c10b6f11c3240f05f82d0f38e1901ed15ca831fc763 c332835425fc6d2a2e06c0c34bc78166c1f175e76a70cc18b287c09036052b6d
  c4e968b0e0616ed88fdbc61db07c99fed3237d550c193774b77b85f327f82a53 c5a0b129b8631a223f5a97aaaec13948e60b103fc094cb0cbb0bc1c420f52128
  c7c36101bc9dd05b27236c186bfd074696a948e6bd620cb77fc771ea976ded3c c806e770467090d23a9f69f25b1f400de11822c446c11b770d2f371b5230bbb6
  cb20ef5339ab5d7e8f4f3b2337d800a973a16032002e314598aa5f36430a55ae cee78a97851f03a11f573450d4b6067cd8d606d29e5e0c132566d1cb201900f6
  cf03d2a112155598ede8a9434874bc677081c0f961e16097c71e26917c40bb1f cfe9687656517d49d2f69cd1d9dbb9a5d534e538c58c8f58c1c115f7debea7c1
  d04b4de2525f98c072c3f07415650838161cfb4dab036516992318f3ffd0175c d26512d065ccd1cdfe0e0547c2a395de7bb9762bf03666a765f566edc1e7e707
  d2bcb151c873ccc1ff143ac7668406a22eed0f10ca5857d3202767b84e520156 d2c6bd15c96b7798552f9844f064a049e9cddca919d031bc30b3e2537d0a70d6
  d2d207f9e1c4ed322b34087730197641ff3ff83a2550c36ea7d314703115e0df d32ff4027840d7c55c3841cbbde0d0c40a2169cdde2494aacb0abd8e80339d54
  d5099e76aa720021a86e007b86378a46f84942303be4be706d512fddb9b93597 d6f56a8245817cea862c088fbb7015cc1278e93dc3965fa6aeb0f208ae3f40a5
  d7521f9075b1533753e7ee769269827454da5c52ce8e39af6ae2e090bfa458a2 d9a6f4e5520f5aa20633a87a3cf96c9bbe6f425b4c5f73971630584577284adf
  dd9db5e5eb361e3c5adb8c9bcae35012fe6604fec97e622deb7331d820042fda ddc9e15e66241b833051a488f60c52e22f1fce40a7bc6b13db374ba9c6f13089
  ddcf1d363fda9c87580dc828e5c4861a336ff5bfef333891b27b1d91af4edb21 deb66e85492f7a8c6266833af1a6755eecce929f6569ebaa01840fdbf85e78a3
  def05ae3421608f2ea6b9074e75463a4efe649fd007cf6f26e18cefbee55cacd defb667ca52da9876dff9d2ceb523a10c66829aeed20c6e0a78f5ff542c9d6af
  df22bc0ec5af36a46c4ed7d7b6358f6ab5de8012c215762b6e95a5dd555ad7b6 df497809276410b1af83a3089855919b92f18848f30aa4a8643bcb10d602170a
  e1ac722e3fb385df71dfc90f2f9d89c094a943eb3b015f8944d6301ccd80db93 e219f58042653c459317d677ea6644099fc6582b885174b31ff4ef0a83da0130
  e2c23b19d53c12795107399a11d5ad71ee4f94cec4432f082fa7cdf08bd6b5c1 e62ac23efcc0b5c2c835fe094bcf1f9c2b3a9e4b4db58f187be2f58f25a3475f
  e71747a05643da0d8665fba98c29a6de80bd277323a2a6f6043a4b95bfe57c10 eb785e8ee7df2a812589565980a2ab3b9bddb8a4d9017507cfab74dbb3cf8940
  ec4a7b478323f11dc343de35499ef5e9dd915d4a6dbe2e095a060cce8bfb1d62 ec8844717cc0882e9f6c658025725a5d0a75298eb118777073e821ef5ecef5ba
  eca58fe1538581668f8380c54355fafbd81370ef4ad866eccf0308b1b23cd642 ee0996daec5419d597c98fa8b20099a33aacf5f79ecc41be8182d31421ffefb1
  f11af6dd2439d7b3cecbfe75ba1383dbb700a96bbd92d3a7f79717d5b1e92579 f323bfc588b83d4ab3e6d461e79133d7a0c50605cfff650019dd18ac981fdb86
  f375173d02abdc5a57bef289c3c3884f6aa8c2e4f74e73ab9ffa64a14dedb902 f9504dc2cdaf122db9fe67e92862830392bffb1b4a987672400bc7a3a3d1cdf9
  f9a96da8a594c4122bbc93ce912a608a3390db22dc7a9b218ffabffebcec52fe
'@
  # The KaTeX fonts of flutter_math_fork 0.7.4.
  -split @'
  076ecacccedc95379909bcb77ae8321b3c84e246ac585d7ad48b0d2dd4ce7ea7 0ea93868466abdda9d8a7ade5429c333d72604cb8027f45a89109fad56f37db2
  181f761261a61c2aca909519f10a1650e5d5c457bf8ab272d9218bb4f68fcb3b 1c74228270fff6b69c11207af193ba4a9df3205679d2b5a59ea4c6afa47d5330
  2e16724cc46345311b9bba1df70305cbdd5a7d7c02fadb8012388e3b86a805a1 30a340e7be0633c46ab02e8c785b70a0c2af9535b20731eef46edab2cb8e9ab9
  334f933a72d058b6c48afffacbdbc26d876a5836caab3ad9a3053e65ab00cd90 55d56f5a9989b75015060e0780a67d077a3e384dc53eeac750f45b1fc3bf80d0
  5d1f693d3abbfe380ec17587d0127a14389d5d9ad63265575efd692b97c7b046 7a9f51ca341ba9367d7dd6897a80c7fa371694b0fa97ffd4444256cf8b000c68
  7fb43e3bc460c918cc1bc285ba333d918aa94ffd785c61746f04217d2a07c561 82af052b616478aa46a690a1f6337f23b529ee6fd7f6a58fa8939fee31c772e4
  85f9f2224f9d30491039423bd936340739c6a4fdcf6f313bfdd9a23731785c6c 8f7ded0679aabf079c651e003d7bd02b749d62b06feb67cb7a089584bc8b74d9
  afba779276abb90d01d7dd4fb5690842738900749074106ab2d95efde4f35863 b43cecc782fea7c1f765e3cd434c724230f3d427d8c8fd8c32112d82920f519d
  bb58709dd6babc8831cbcd714db69a90ed60da20f4e37bf7b06e680ee007a180 d8864703a46f8f8480ce559f0b45e427ea45dc896c83b69650b8d6996b192261
  ed6f3b5e041d169286db66d08b4887959d12affa1b39428be03cff3df0b00e0c ef8bbd91d323fef1ec40bc046fe1e90dfc6c332619c59d912a893eb9a9fcea1d
'@
}

# The README.txt of every version of package-windows.ps1: SHA-256 with LF line
# endings, no BOM and the first line (version and commit) replaced by 'Noted'.
function Get-OldReadmeHashes {
  -split @'
  d42beb8c74fc748d4d500066271e4deb0a829c6447d1f7cbb93e24b128f9135c 9f2712e91eca09fcc93ea5cf9efd4250989ce58f2f3d4ba4df0f8755cbee186d
  2d165ce95d9f9799d22e4f756ca58303050670ff0b7c2b1540f2827f6910d90f 12778bb2df7543afe821ce50a32d3c2e81f42ef4b89df6469d36d2df4d799a23
  18c8ebbe36e0ed047966e5aee6e36f8aa39d6102ef6ca97b27972115792e74d5 517f752d30fd8ad80720b22463de877b847c081eab9db54e9d2b4d18db2ca538
  9580b5a9aface9e9004ffe8aa6bd49a4b7bae7fdb293d987f2e180b1eb8dd16c 290b664f7f4bba0166371180a4bd4ced347580c1c777fb4f10465dbc5bce31f5
  887392db73f0405f8ec558f3f079b3a9f171b41b24e938e80af7fc9bed0301f9 1b672b4f4329e65d81b3a437adfac3e1a12132782bcbb0a87feffca91dea211c
  d51ba15c18411f13822966b18230d7781f7ed76568463a353f1f038d086814d1
'@
}

function Get-OldHash([byte[]]$Bytes) {
  $sha = [Security.Cryptography.SHA256]::Create()
  try { [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '').ToLowerInvariant() } finally { $sha.Dispose() }
}

# --- Whether a file is as Noted shipped it -------------------------------------
# A path alone never makes a file Noted's: the user may have put their own file
# there. Its content is read through the hold it is deleted by, and every doubt
# is a no, which leaves the file.

# The bytes from $At on, exactly $Count of them, or an error.
function Read-OldBytes($Hold, [long]$At, [int]$Count) {
  $s = $Hold.Stream
  if ($At -lt 0 -or $At + $Count -gt $s.Length) { throw 'the file is too short' }
  $s.Position = $At
  $b = New-Object byte[] $Count
  $got = 0
  while ($got -lt $Count) {
    $n = $s.Read($b, $got, $Count - $got)
    if ($n -le 0) { throw 'the file could not be read to its end' }
    $got += $n
  }
  , $b
}

# Whether the bytes $Hex (as in '7F-45') are at $At.
function Test-OldMagic($Hold, [long]$At, [string]$Hex) {
  [BitConverter]::ToString((Read-OldBytes $Hold $At (($Hex.Length + 1) / 3))) -eq $Hex
}

# The whole file as text, or an error when it is not UTF-8 or larger than any
# text file Noted ships.
function Read-OldText($Hold) {
  if ($Hold.Stream.Length -gt 4MB) { throw 'the file is too large' }
  $utf8 = New-Object Text.UTF8Encoding($false, $true)
  $utf8.GetString((Read-OldBytes $Hold 0 ([int]$Hold.Stream.Length))).TrimStart([char]0xFEFF)
}

function Get-OldStreamHash($Stream) {
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    $Stream.Position = 0
    [BitConverter]::ToString($sha.ComputeHash([IO.Stream]$Stream)).Replace('-', '').ToLowerInvariant()
  } finally { $sha.Dispose() }
}

# A Windows program: MZ, and PE\0\0 where its header says.
function Test-OldImage($Hold) {
  if (-not (Test-OldMagic $Hold 0 '4D-5A')) { return $false }
  Test-OldMagic $Hold ([BitConverter]::ToInt32((Read-OldBytes $Hold 0x3C 4), 0)) '50-45-00-00'
}

# AssetManifest.bin: a map in Flutter's standard message codec (13, the number
# of entries, then a string, 7, as the first key). 13 alone is also how a text
# file that starts with an empty line begins.
function Test-OldAssetMap($Hold) {
  if (-not (Test-OldMagic $Hold 0 '0D')) { return $false }
  $size = (Read-OldBytes $Hold 1 1)[0]
  if ($size -eq 0) { return $Hold.Stream.Length -eq 2 }
  $key = if ($size -eq 254) { 4 } elseif ($size -eq 255) { 6 } else { 2 }
  Test-OldMagic $Hold $key '07'
}

# The JSON files the Flutter tool writes, by what is in them.
function Test-OldJson([string]$Name, $Hold) {
  $text = (Read-OldText $Hold).Trim()
  # Assigned first: 5.1 writes a list as one object, 7 item by item.
  $json = ConvertFrom-Json -InputObject $text
  if ($Name -eq 'FontManifest.json') {
    # [{"family":"...","fonts":[{"asset":"..."}]}]
    if ($text[0] -ne '[' -or -not @($json).Count) { return $false }
    foreach ($family in @($json)) {
      if ((@($family.PSObject.Properties | ForEach-Object { $_.Name }) -join ',') -cne 'family,fonts') { return $false }
      if ($family.family -isnot [string] -or -not @($family.fonts).Count) { return $false }
      foreach ($font in @($family.fonts)) { if ($font.asset -isnot [string]) { return $false } }
    }
    return $true
  }
  if ($text[0] -ne '{') { return $false }
  $entries = @($json.PSObject.Properties)
  if ($Name -eq 'NativeAssetsManifest.json') {
    return (@($entries | ForEach-Object { $_.Name }) -join ',') -ceq 'format-version,native-assets'
  }
  if ($Name -eq 'version.json') { return $json.app_name -ceq 'noted' -and $json.version -is [string] }
  # AssetManifest.json: {"<asset>":["<asset>", ...]}
  if (-not $entries.Count) { return $false }
  foreach ($e in $entries) { if ($e.Value -isnot [array] -or $e.Value -cnotcontains $e.Name) { return $false } }
  $true
}

# Whether $Text is an installed-files.txt as Write-InstalledFileList in
# build-installer.ps1 wrote it: Noted's first line, and a second with the
# SHA-256 of the later lines, each followed by one LF. An edited one is the
# user's. The file's own line endings don't matter.
function Test-OldFileList([string]$Text) {
  $reader = New-Object IO.StringReader($Text)
  $first = $reader.ReadLine()
  $second = $reader.ReadLine()
  if ($first -cnotmatch '^# Noted [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\z') { return $false }
  $rest = New-Object Text.StringBuilder
  while ($null -ne ($line = $reader.ReadLine())) { [void]$rest.Append($line).Append("`n") }
  $second -ceq "# sha256 $(Get-OldHash ([Text.Encoding]::UTF8.GetBytes($rest.ToString())))"
}

# Whether the held file has the form of the build output that belongs at
# $Relative. These differ in each build, so no list of hashes can know them.
# $false for a file that is no build output.
function Test-OldForm([string]$Relative, $Hold) {
  if ($Relative -like '*.exe' -or $Relative -like '*.dll') { return Test-OldImage $Hold }
  $assets = 'data\flutter_assets'
  switch ($Relative) {
    'data\app.so' { return Test-OldMagic $Hold 0 '7F-45-4C-46' }
    # ICU's common data: its magic, and CmnD as the data format.
    'data\icudtl.dat' { return (Test-OldMagic $Hold 2 'DA-27') -and (Test-OldMagic $Hold 12 '43-6D-6E-44') }
    'installed-files.txt' { return Test-OldFileList (Read-OldText $Hold) }
    '.setup-complete' { return (Read-OldText $Hold) -cmatch '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\r?\n)?\z' }
    'noted_mcp.version' { return (Read-OldText $Hold) -cmatch '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?(\r?\n)?\z' }
    "$assets\NOTICES.Z" { return Test-OldMagic $Hold 0 '1F-8B-08' }
    "$assets\fonts\MaterialIcons-Regular.otf" { return (Test-OldMagic $Hold 0 '4F-54-54-4F') -or (Test-OldMagic $Hold 0 '00-01-00-00') }
    "$assets\AssetManifest.bin" { return Test-OldAssetMap $Hold }
    # The identifier of a compiled shader (IPLR).
    "$assets\shaders\ink_sparkle.frag" { return Test-OldMagic $Hold 4 '49-50-4C-52' }
    "$assets\shaders\stretch_effect.frag" { return Test-OldMagic $Hold 4 '49-50-4C-52' }
  }
  foreach ($name in 'AssetManifest.json', 'FontManifest.json', 'NativeAssetsManifest.json', 'version.json') {
    if ($Relative -eq "$assets\$name") { return Test-OldJson $name $Hold }
  }
  $false
}

function Test-OldReadme($Hold) {
  $text = (Read-OldText $Hold).Replace("`r`n", "`n")
  $at = $text.IndexOf("`n")
  if ($at -lt 0 -or $text.Substring(0, $at) -cnotmatch '^Noted [0-9]+\.[0-9]+\.[0-9]+(\+[0-9]+)? \(([0-9a-f]{4,40})?\) for Windows x64$') { return $false }
  (Get-OldReadmeHashes) -contains (Get-OldHash ([Text.Encoding]::UTF8.GetBytes('Noted' + $text.Substring($at))))
}

# Whether the held file has the same bytes as A's file at the same path.
function Test-OldInstalled([string]$Relative, $Hold, [string]$Hash, $Roots) {
  $path = Join-OldPath $Roots.A $Relative
  if (-not [IO.File]::Exists($path)) { return $false }
  $s = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
  try { $s.Length -eq $Hold.Stream.Length -and (Get-OldStreamHash $s) -ceq $Hash } finally { $s.Dispose() }
}

# Whether the held file, whose path is Noted's, is a file Noted shipped: a build
# output of that form, a shipped version, or the same as A's.
function Test-OldShipped([string]$Relative, $Hold, $Roots) {
  try { if (Test-OldForm $Relative $Hold) { return $true } } catch { }
  try {
    $hash = Get-OldStreamHash $Hold.Stream
    if ((Get-OldShippedHashes) -contains $hash) { return $true }
  } catch { return $false }
  try { if (Test-OldInstalled $Relative $Hold $hash $Roots) { return $true } } catch { }
  try { $Relative -eq 'README.txt' -and (Test-OldReadme $Hold) } catch { $false }
}

# The relative paths (backslashes) that can be Noted's own. A's list adds its
# names only when it is as Noted wrote it.
function Get-OldOwnFiles($Roots) {
  $own = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  foreach ($n in Get-OldFixedFiles) { [void]$own.Add($n) }
  $list = Join-Path $Roots.A 'installed-files.txt'
  if ([IO.File]::Exists($list)) {
    $text = [IO.File]::ReadAllText($list)
    if (Test-OldFileList $text) {
      foreach ($line in $text -split '\r\n|\r|\n') { if ($line -and -not $line.StartsWith('#')) { [void]$own.Add($line.Trim()) } }
    }
  }
  , $own
}

# --- Paths -------------------------------------------------------------------

function Join-OldPath([string]$Folder, [string]$Relative) {
  foreach ($part in $Relative -split '\\') { $Folder = Join-Path $Folder $part }
  $Folder
}

function Test-OldLink([string]$Path) {
  try { [bool]([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) } catch { $false }
}
function Test-OldRealFolder([string]$Path) { [IO.Directory]::Exists($Path) -and -not (Test-OldLink $Path) }
function Test-OldRealFile([string]$Path) { [IO.File]::Exists($Path) -and -not (Test-OldLink $Path) }

# $Path is $Folder or inside it.
function Test-OldUnder([string]$Path, [string]$Folder) {
  if (-not $Path -or -not $Folder) { return $false }
  $sep = [IO.Path]::DirectorySeparatorChar
  $p = [IO.Path]::GetFullPath($Path).TrimEnd($sep) + $sep
  $p.StartsWith([IO.Path]::GetFullPath($Folder).TrimEnd($sep) + $sep, [StringComparison]::OrdinalIgnoreCase)
}

# --- Old copies --------------------------------------------------------------

# What makes a folder with a noted.exe in it a Noted: Flutter beside it.
function Test-OldFlutter([string]$Folder) {
  $data = Join-Path $Folder 'data'
  (Test-OldRealFile (Join-Path $Folder 'flutter_windows.dll')) -or
    ((Test-OldRealFolder $data) -and (Test-OldRealFolder (Join-Path $data 'flutter_assets')))
}

# Whether the folder $Folder, a child of P, is an old copy of Noted.
function Test-OldCopy([string]$Folder, $Roots) {
  try {
    $name = [IO.Path]::GetFileName($Folder)
    if (-not ($name -eq 'Noted' -or $name -like 'Noted.*' -or $name -like 'Noted-*')) { return $false }
    if (-not (Test-OldRealFolder $Roots.P) -or -not (Test-OldRealFolder $Folder)) { return $false }
    $exe = Join-Path $Folder 'noted.exe'
    if (-not (Test-OldRealFile $exe) -or -not (Test-RunnableImage $exe).Ok) { return $false }
    if (-not (Test-OldFlutter $Folder)) { return $false }
    # Notes, settings or a build live here: not a copy to remove.
    $marks = 'noted-binder.json', 'settings.json', 'binders.json', 'pages', '.git', 'pubspec.yaml', 'CMakeLists.txt', 'CMakeCache.txt'
    foreach ($e in (New-Object IO.DirectoryInfo $Folder).GetFileSystemInfos()) {
      if ($marks -contains $e.Name -or $e.Name -like '*.canvas') { return $false }
    }
    if ((Test-OldUnder $Roots.A $Folder) -or (Test-OldUnder $Folder $Roots.A) -or (Test-OldUnder $Roots.Self $Folder)) { return $false }
    $true
  } catch { $false }
}

function Find-OldCopy($Roots) {
  if (-not (Test-OldRealFolder $Roots.P)) { return }
  $found = @((New-Object IO.DirectoryInfo $Roots.P).GetDirectories() | ForEach-Object { $_.FullName } | Where-Object { Test-OldCopy $_ $Roots })
  $found | Sort-Object
}

# --- Shortcuts ---------------------------------------------------------------

# Whether a shortcut or association to $Target opens another Noted: a
# noted.exe that is not A's and is gone or is a Noted copy's (Test-OldFlutter).
function Test-OldTarget([string]$Target, $Roots) {
  if (-not $Target) { return $false }
  try {
    $t = [Environment]::ExpandEnvironmentVariables($Target)
    if ($t.IndexOfAny([char[]]'*?"<>|') -ge 0 -or -not [IO.Path]::IsPathRooted($t)) { return $false }
    if ([IO.Path]::GetFileName($t) -ne 'noted.exe') { return $false }
    if ([IO.Path]::GetFullPath($t) -eq [IO.Path]::GetFullPath($Roots.Exe)) { return $false }
    -not [IO.File]::Exists($t) -or (Test-OldFlutter ([IO.Path]::GetDirectoryName($t)))
  } catch { $false }
}

# *.lnk on the Desktop and in the taskbar's pinned folder, and anywhere in the
# Start menu's Programs (Startup included), not through links.
function Get-OldShortcutFiles($Roots) {
  function Get-Links([string]$Folder) {
    try { @((New-Object IO.DirectoryInfo $Folder).GetFiles('*.lnk') | Where-Object { $_.Extension -eq '.lnk' } | ForEach-Object { $_.FullName }) | Sort-Object } catch { }
  }
  if ($Roots.Desktop -and [IO.Directory]::Exists($Roots.Desktop)) {
    foreach ($f in Get-Links $Roots.Desktop) { @{ Path = $f; Where = 'desktop' } }
  }
  if ($Roots.Programs -and [IO.Directory]::Exists($Roots.Programs)) {
    $startup = Join-Path $Roots.Programs 'Startup'
    $todo = New-Object Collections.Generic.Stack[string]
    $todo.Push($Roots.Programs)
    while ($todo.Count) {
      $folder = $todo.Pop()
      $where = if (Test-OldUnder $folder $startup) { 'startup' } else { 'startmenu' }
      foreach ($f in Get-Links $folder) { @{ Path = $f; Where = $where } }
      try { foreach ($d in (New-Object IO.DirectoryInfo $folder).GetDirectories()) { if (-not (Test-OldLink $d.FullName)) { $todo.Push($d.FullName) } } } catch { }
    }
  }
  if ($Roots.Taskbar -and [IO.Directory]::Exists($Roots.Taskbar)) {
    foreach ($f in Get-Links $Roots.Taskbar) { @{ Path = $f; Where = 'taskbar' } }
  }
}

# @{ Opens = the shortcuts that open another Noted; Unreadable = paths }.
function Find-OldShortcut($Roots) {
  $opens = @()
  $unreadable = @()
  foreach ($f in @(Get-OldShortcutFiles $Roots)) {
    try { $target = Get-OldShortcutTarget $f.Path } catch { $unreadable += $f.Path; continue }
    # A '?' stands for a character that could not be read.
    if ($target -and $target.Contains('?')) { $unreadable += $f.Path; continue }
    if (Test-OldTarget $target $Roots) {
      $opens += @{ Kind = 'shortcut'; Name = [IO.Path]::GetFileNameWithoutExtension($f.Path); Where = $f.Where; Target = $target; Path = $f.Path }
    }
  }
  @{ Opens = $opens; Unreadable = $unreadable }
}

# --- Associations ------------------------------------------------------------

# The keys install-shortcuts.ps1 makes: the command, and the icon value.
function Get-OldAssociationSpecs {
  $verb = 'SystemFileAssociations\.json\shell\Noted.OpenBinder'
  @{ Name = '.canvas pages'; Command = 'Noted.Page\shell\open\command'; IconKey = 'Noted.Page\DefaultIcon'; IconName = '' }
  @{ Name = 'Open with'; Command = 'Applications\noted.exe\shell\open\command'; IconKey = 'Applications\noted.exe\DefaultIcon'; IconName = '' }
  @{ Name = 'Open in Noted (binders)'; Command = "$verb\command"; IconKey = $verb; IconName = 'Icon' }
}

# @{ Program; Rest } of an open command, or $null.
function Split-OldCommand([string]$Command) {
  if ($Command -match '^\s*"([^"]*)"(.*)$' -or $Command -match '^\s*(.+?\.exe)(?=\s|$)(.*)$') { return @{ Program = $Matches[1]; Rest = $Matches[2] } }
  $null
}

function Find-OldAssociation($Roots) {
  foreach ($spec in Get-OldAssociationSpecs) {
    $c = Split-OldCommand (Get-OldClassValue $Roots $spec.Command '')
    if ($c -and (Test-OldTarget $c.Program $Roots)) {
      @{ Kind = 'association'; Name = $spec.Name; Where = ''; Target = $c.Program; Path = "HKCU\$($Roots.ClassesKey)\$($spec.Command)"; Spec = $spec }
    }
  }
}

# --- The list ----------------------------------------------------------------

function Get-OldList($Roots) {
  # Without an installed Noted there is nothing to point at.
  if (-not (Test-OldRealFile $Roots.Exe)) { return @{ Copies = @(); Opens = @(); Unreadable = @() } }
  $shortcuts = Find-OldShortcut $Roots
  @{
    Copies     = @(Find-OldCopy $Roots)
    Opens      = @($shortcuts.Opens) + @(Find-OldAssociation $Roots)
    Unreadable = @($shortcuts.Unreadable)
  }
}

function Get-OldToken($Found) {
  $lines = @(foreach ($c in $Found.Copies) { "copy|$c" }) +
    @(foreach ($o in $Found.Opens) { "$($o.Kind)|$($o.Name)|$($o.Where)|$($o.Target)|$($o.Path)" })
  $sorted = [string[]]@($lines)
  [Array]::Sort($sorted, [StringComparer]::Ordinal)
  Get-OldHash ([Text.Encoding]::UTF8.GetBytes($sorted -join "`n"))
}

function ConvertTo-OldOpen($Open) { [ordered]@{ kind = $Open.Kind; name = $Open.Name; where = $Open.Where; target = $Open.Target } }

function Invoke-OldList($Roots) {
  Initialize-OldNative
  $found = Get-OldList $Roots
  [ordered]@{
    copies = [object[]]@(foreach ($c in $found.Copies) { [ordered]@{ path = $c } })
    opens  = [object[]]@(foreach ($o in $found.Opens) { ConvertTo-OldOpen $o })
    token  = Get-OldToken $found
  }
}

# --- Held folders and files ----------------------------------------------------
# The Windows calls, over mcp-install.ps1's held files. Tests off Windows
# replace these functions.

function Open-OldRootFolder([string]$Path) { [NotedHeldFile]::HoldFolder($Path) }

# A folder directly in the held folder $Parent.
function Open-OldSubFolder($Parent, [string]$Name) {
  $path = $Parent.Path + '\' + $Name
  $h = [NotedHeldFile]::HoldFolder($path)
  if (-not [string]::Equals($h.Path, $path, [StringComparison]::OrdinalIgnoreCase)) {
    $h.Dispose()
    throw "$path is not directly inside $($Parent.Path)"
  }
  $h
}

# A program is opened for writing with no sharing, which fails while it runs.
function Open-OldFile($Folder, [string]$Name, [bool]$Program) {
  if ($Program) { [NotedHeldFile]::HoldProgram($Folder, $Name) } else { [NotedHeldFile]::HoldToAct($Folder, $Name, $false) }
}

function Remove-OldHold($Hold) { Remove-McpHold $Hold }
# Removes the held folder if it is empty, else returns the error. It is held
# again with DELETE access first (a folder held with it could not be listed),
# its parent still held, and must be the same folder.
function Remove-OldFolderHold($Hold) {
  $h = $null
  try {
    $Hold.Dispose()
    $h = [NotedHeldFile]::HoldFolderToRemove($Hold.Path)
    if ($h.Identity -cne $Hold.Identity) { return -1 }
    [NotedHeldFile]::RemoveFolder($h)
    0
  } catch {
    $c = Get-HoldErrorCode $_.Exception
    if ($c -eq 0) { -2 } else { $c }
  } finally { if ($h) { $h.Dispose() } }
}

# --- Removing a copy ---------------------------------------------------------

function Test-OldProgram([string]$Name) { $Name -eq 'noted.exe' -or $Name -eq 'noted_mcp.exe' -or $Name -like '*.dll' }

# The order of removal: what a copy is found by goes last, noted.exe at the
# very end, so a copy stopped halfway is found again.
function Get-OldRank([string]$Relative) {
  if ($Relative -eq 'noted.exe') { return 3 }
  if ($Relative -eq 'flutter_windows.dll') { return 2 }
  if ($Relative -like 'data\flutter_assets\*') { return 1 }
  0
}

# A copy that stays, and why.
function New-OldKept([string]$Why) { @{ Removed = $false; Why = $Why } }

# Removes the files Noted shipped from the old copy $Folder (the path is Noted's
# and the content is recognised) and the folders that are then empty. Returns
# @{ Removed; Why }.
function Remove-OldCopy([string]$Folder, $Roots) {
  function Get-Why($Exception) { if (@(5, 32, 33) -contains (Get-HoldErrorCode $Exception)) { 'open' } else { 'failed' } }
  $holds = New-Object Collections.ArrayList
  try {
    $folders = New-Object Collections.ArrayList
    $files = New-Object Collections.ArrayList
    try {
      $p = Open-OldRootFolder $Roots.P
      [void]$holds.Add($p)
      $d = Open-OldSubFolder $p ([IO.Path]::GetFileName($Folder))
      [void]$holds.Add($d)
      [void]$folders.Add(@{ Hold = $d; Relative = '' })
      # The whole copy is walked, and every folder held, before anything goes.
      for ($i = 0; $i -lt $folders.Count; $i++) {
        $f = $folders[$i]
        foreach ($e in (New-Object IO.DirectoryInfo $f.Hold.Path).GetFileSystemInfos()) {
          if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) { return (New-OldKept 'link') }
          $rel = if ($f.Relative) { "$($f.Relative)\$($e.Name)" } else { $e.Name }
          if ($e -is [IO.DirectoryInfo]) {
            $h = Open-OldSubFolder $f.Hold $e.Name
            [void]$holds.Add($h)
            [void]$folders.Add(@{ Hold = $h; Relative = $rel })
          } else {
            [void]$files.Add(@{ Folder = $f.Hold; Name = $e.Name; Relative = $rel; ReadOnly = [bool]($e.Attributes -band [IO.FileAttributes]::ReadOnly) })
          }
        }
      }
    } catch { return (New-OldKept (Get-Why $_.Exception)) }
    if (-not (Test-OldCopy $Folder $Roots)) { return (New-OldKept 'failed') }

    $own = Get-OldOwnFiles $Roots
    $remove = New-Object Collections.ArrayList
    $users = $false
    $readOnly = $false
    # Programs first: while one runs, nothing of the copy is touched.
    foreach ($file in @($files | Where-Object { Test-OldProgram $_.Name })) {
      if ($file.ReadOnly) { return (New-OldKept 'readonly') }
      try { $h = Open-OldFile $file.Folder $file.Name $true } catch { return (New-OldKept (Get-Why $_.Exception)) }
      [void]$holds.Add($h)
      if ($own.Contains($file.Relative) -and (Test-OldShipped $file.Relative $h $Roots)) { [void]$remove.Add(@{ Hold = $h; Relative = $file.Relative }) } else { $users = $true }
    }
    foreach ($file in @($files | Where-Object { -not (Test-OldProgram $_.Name) })) {
      if (-not $own.Contains($file.Relative)) { $users = $true; continue }
      if ($file.ReadOnly) { $readOnly = $true; continue }
      try {
        $h = Open-OldFile $file.Folder $file.Name $false
        [void]$holds.Add($h)
        if (-not (Test-OldShipped $file.Relative $h $Roots)) { $users = $true; $h.Dispose(); continue }
      } catch { return (New-OldKept (Get-Why $_.Exception)) }
      [void]$remove.Add(@{ Hold = $h; Relative = $file.Relative })
    }

    foreach ($r in @($remove | Sort-Object @{ Expression = { Get-OldRank $_.Relative } }, @{ Expression = { $_.Relative } })) {
      $code = Remove-OldHold $r.Hold
      if ($code -ne 0) { return (New-OldKept $(if (@(5, 32, 33) -contains $code) { 'open' } else { 'failed' })) }
    }
    # Only empty folders go, the deepest first.
    $code = 0
    for ($i = $folders.Count - 1; $i -ge 0; $i--) { $code = Remove-OldFolderHold $folders[$i].Hold }
    if (-not [IO.Directory]::Exists($Folder)) { return @{ Removed = $true; Why = $null } }
    # $code is the copy's own folder's: open when a program has it.
    New-OldKept $(if ($readOnly) { 'readonly' } elseif ($users) { 'files' } elseif ($code -eq 32) { 'open' } else { 'failed' })
  } finally {
    for ($i = $holds.Count - 1; $i -ge 0; $i--) { $holds[$i].Dispose() }
  }
}

# --- Move --------------------------------------------------------------------

# Whether an AI app has the copy's own server registered (early packages and
# register-mcp.ps1 -NoCopy register it in place), or a client config is there
# and can't be read. Nothing of those files leaves this function.
function Test-OldRegistered([string]$Copy, $Roots) {
  $needle = (Join-Path $Copy 'noted_mcp.exe') -replace '[\\/]+', '/'
  foreach ($config in $Roots.ClientConfigs) {
    try {
      $stream = [IO.File]::Open($config, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]'ReadWrite, Delete'))
      try { $text = (New-Object IO.StreamReader($stream)).ReadToEnd() } finally { $stream.Dispose() }
    } catch {
      $e = $_.Exception.GetBaseException()
      if ($e -is [IO.FileNotFoundException] -or $e -is [IO.DirectoryNotFoundException]) { continue }
      return $true
    }
    # As it is, and with JSON's \uXXXX escapes read.
    $read = [regex]::Replace($text, '\\u([0-9a-fA-F]{4})', { param($m) [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) })
    foreach ($t in $text, $read) {
      if (($t -replace '[\\/]+', '/').IndexOf($needle, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
  }
  $false
}

# Both setup mutexes, or $null when a setup or an uninstall (or another -Move)
# has one.
function Enter-OldSetupLock([string[]]$Names) {
  $held = @()
  foreach ($name in $Names) {
    $new = $false
    $m = $null
    try { $m = New-Object Threading.Mutex($false, $name, [ref]$new) } catch { }
    if (-not $m -or -not $new) {
      if ($m) { $m.Dispose() }
      foreach ($h in $held) { $h.Dispose() }
      return $null
    }
    $held += $m
  }
  , $held
}

function Move-OldAssociation($Open, $Roots) {
  $spec = $Open.Spec
  $command = Split-OldCommand (Get-OldClassValue $Roots $spec.Command '')
  Set-OldClassValue $Roots $spec.Command '' ('"' + $Roots.Exe + '"' + $command.Rest)
  $icon = Get-OldClassValue $Roots $spec.IconKey $spec.IconName
  if ($null -ne $icon) { Set-OldClassValue $Roots $spec.IconKey $spec.IconName "$($Roots.Exe),0" }
  $now = Split-OldCommand (Get-OldClassValue $Roots $spec.Command '')
  [bool]($now -and $now.Program -eq $Roots.Exe)
}

function Invoke-OldMove($Roots, [string]$Token) {
  $answer = [ordered]@{ result = 'failed'; moved = [object[]]@(); removed = [object[]]@(); left = [object[]]@() }
  try { Initialize-OldNative } catch { return $answer }
  $locks = Enter-OldSetupLock $Roots.Mutexes
  if ($null -eq $locks) { $answer.result = 'busy'; return $answer }
  try {
    $found = Get-OldList $Roots
    if ((Get-OldToken $found) -cne $Token) { $answer.result = 'changed'; return $answer }
    if (-not (Test-OldRealFile $Roots.Exe)) { return $answer }
    $moved = @()
    $left = @()
    foreach ($path in $found.Unreadable) { $left += [ordered]@{ path = $path; why = 'failed' } }
    # Shortcuts, then associations, then folders. Each change is read back.
    $associations = $false
    foreach ($o in $found.Opens) {
      $ok = $false
      try {
        if ($o.Kind -eq 'shortcut') {
          Set-OldShortcutTarget $o.Path $Roots.Exe
          $ok = (Get-OldShortcutTarget $o.Path) -eq $Roots.Exe
        } else {
          $associations = $true
          $ok = Move-OldAssociation $o $Roots
        }
      } catch { }
      if ($ok) { $moved += ConvertTo-OldOpen $o } else { $left += [ordered]@{ path = $o.Path; why = 'failed' } }
    }
    if ($associations -and $Roots.RealClasses) { try { Send-OldAssociationsChanged } catch { } }
    $still = @((Find-OldShortcut $Roots).Opens) + @(Find-OldAssociation $Roots)
    $removed = @()
    foreach ($copy in $found.Copies) {
      if (@($still | Where-Object { Test-OldUnder ([Environment]::ExpandEnvironmentVariables($_.Target)) $copy }).Count -or (Test-OldRegistered $copy $Roots)) {
        $left += [ordered]@{ path = $copy; why = 'opened' }
        continue
      }
      $r = Remove-OldCopy $copy $Roots
      if ($r.Removed) { $removed += $copy } else { $left += [ordered]@{ path = $copy; why = $r.Why } }
    }
    $answer.result = 'done'
    $answer.moved = [object[]]$moved
    $answer.removed = [object[]]$removed
    $answer.left = [object[]]$left
    $answer
  } finally {
    foreach ($m in $locks) { $m.Dispose() }
  }
}

# --- The MCP server ----------------------------------------------------------

# Design section 5: an installed server that answers with a lower version than
# A's is replaced by A's, under 0293's rules. None is ever installed.
function Invoke-OldRefresh($Roots) {
  $dir = Join-OldPath $Roots.Local 'Noted\mcp'
  $status = @{}
  $path = $null
  try {
    # A stopped install can leave the copy under its aside name only.
    if (-not [IO.Directory]::Exists($dir) -or -not (@([IO.Directory]::GetFiles($dir) | ForEach-Object { [IO.Path]::GetFileName($_) }) -match '^noted_mcp(\.old-[0-9a-f]{32})?\.exe$')) {
      return [ordered]@{ result = 'none' }
    }
    $source = Join-Path $Roots.A 'noted_mcp.exe'
    # Without a version nothing is replaced, but a missing copy still comes back.
    $version = ''
    try { $version = Get-McpExpectedVersion -Exe $source -Pubspec '' } catch { }
    $path = Install-McpServer $source $Roots.Local -ExpectVersion $version -Status $status -UpgradeOnly 6>$null
  } catch { }
  $result = if ($status.Result) { $status.Result } elseif ($path) { 'updated' } else { 'failed' }
  [ordered]@{ result = $result }
}

# --- Shortcuts, the registry and Explorer --------------------------------------
# Tests off Windows replace these functions too.

function Get-OldNativeSource {
@'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

// IShellLinkW: WScript.Shell cannot read or write every Unicode path.
public static class NotedShortcut {
  [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
  class ShellLink { }

  [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IShellLinkW {
    void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder file, int length, IntPtr findData, uint flags);
    void GetIDList(out IntPtr list);
    void SetIDList(IntPtr list);
    void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int length);
    void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
    void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder dir, int length);
    void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string dir);
    void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder args, int length);
    void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string args);
    void GetHotkey(out short key);
    void SetHotkey(short key);
    void GetShowCmd(out int show);
    void SetShowCmd(int show);
    void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int length, out int index);
    void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string path, int index);
    void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
    void Resolve(IntPtr window, uint flags);
    void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
  }

  [DllImport("shell32.dll")]
  static extern void SHChangeNotify(int e, uint flags, IntPtr a, IntPtr b);

  public static void AssociationsChanged() { SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero); }

  static IShellLinkW Load(string lnk, int mode) {
    IShellLinkW link = (IShellLinkW)new ShellLink();
    ((IPersistFile)link).Load(lnk, mode);
    return link;
  }

  public static string Target(string lnk) {
    IShellLinkW link = Load(lnk, 0);
    try {
      StringBuilder s = new StringBuilder(32768);
      link.GetPath(s, s.Capacity, IntPtr.Zero, 0);
      return s.ToString();
    } finally { Marshal.FinalReleaseComObject(link); }
  }

  // The target, working folder and icon; everything else stays.
  public static void Retarget(string lnk, string exe, string folder) {
    IShellLinkW link = Load(lnk, 2);
    try {
      link.SetPath(exe);
      link.SetWorkingDirectory(folder);
      link.SetIconLocation(exe, 0);
      ((IPersistFile)link).Save(lnk, true);
    } finally { Marshal.FinalReleaseComObject(link); }
  }
}
'@
}

# Compiles the held-file and shortcut types; throws where Add-Type is not
# allowed, before anything is changed.
function Initialize-OldNative {
  Initialize-NotedHeldFile
  if (-not ('NotedShortcut' -as [type])) { Add-Type -TypeDefinition (Get-OldNativeSource) }
}

function Get-OldShortcutTarget([string]$Lnk) { [NotedShortcut]::Target($Lnk) }
function Set-OldShortcutTarget([string]$Lnk, [string]$Exe) { [NotedShortcut]::Retarget($Lnk, $Exe, (Split-Path -Parent $Exe)) }
function Send-OldAssociationsChanged { [NotedShortcut]::AssociationsChanged() }

# The value under the classes key, or $null when the key or value is missing.
function Get-OldClassValue($Roots, [string]$SubKey, [string]$Name) {
  $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$($Roots.ClassesKey)\$SubKey")
  if (-not $k) { return $null }
  try { $k.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } finally { $k.Close() }
}

# Rewrites a value that is there; no key is made.
function Set-OldClassValue($Roots, [string]$SubKey, [string]$Name, [string]$Value) {
  $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$($Roots.ClassesKey)\$SubKey", $true)
  if (-not $k) { return }
  try { $k.SetValue($Name, $Value, $k.GetValueKind($Name)) } finally { $k.Close() }
}

# --- Main --------------------------------------------------------------------

$ErrorActionPreference = 'Stop'
try {
  . (Join-Path $PSScriptRoot 'mcp-install.ps1')
  $roots = New-OldRoots $LocalAppData $Desktop $Programs $Taskbar $ClassesKey $SetupMutex $ClientConfig $PSScriptRoot
  if (@($List, $Move, $RefreshServer | Where-Object { $_ }).Count -ne 1) { throw 'pass one of -List, -Move and -RefreshServer' }
  $answer = if ($List) { Invoke-OldList $roots 3>$null 6>$null }
  elseif ($Move) {
    if ($Token -cnotmatch '^[0-9a-f]{64}$') { throw '-Move needs the -Token that -List gave' }
    Invoke-OldMove $roots $Token 3>$null 6>$null
  } else { Invoke-OldRefresh $roots 3>$null 6>$null }
  $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes((ConvertTo-Json -InputObject $answer -Depth 5 -Compress))
  $out = [Console]::OpenStandardOutput()
  $out.Write($bytes, 0, $bytes.Length)
  $out.Flush()
  exit 0
} catch {
  [Console]::Error.WriteLine($_.Exception.Message)
  exit 1
}
