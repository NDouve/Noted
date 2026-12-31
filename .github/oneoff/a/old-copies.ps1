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
# package-windows.ps1 and build-installer.ps1 add.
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

# SHA-256 of every version of install-shortcuts.ps1, register-mcp.ps1,
# mcp-install.ps1 and LICENSE in the history, with LF and with CRLF line
# endings. A file equal to A's file of the same name is shipped too, so the
# versions that ship with A need no line here.
function Get-OldScriptHashes {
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

# README.txt, LICENSE and scripts go only when they are as they were shipped.
function Test-OldGated([string]$Relative) {
  $leaf = ($Relative -split '\\')[-1]
  $leaf -eq 'README.txt' -or $leaf -eq 'LICENSE' -or $leaf -like '*.ps1'
}

function Test-OldShippedBytes([string]$Relative, [byte[]]$Bytes, $Roots) {
  $hash = Get-OldHash $Bytes
  if ((Get-OldScriptHashes) -contains $hash) { return $true }
  $installed = Join-OldPath $Roots.A $Relative
  try { if ([IO.File]::Exists($installed) -and (Get-OldHash ([IO.File]::ReadAllBytes($installed))) -eq $hash) { return $true } } catch { }
  if ($Relative -ne 'README.txt') { return $false }
  $text = (New-Object Text.UTF8Encoding($false)).GetString($Bytes).TrimStart([char]0xFEFF).Replace("`r`n", "`n")
  $at = $text.IndexOf("`n")
  if ($at -lt 0 -or $text.Substring(0, $at) -cnotmatch '^Noted [0-9]+\.[0-9]+\.[0-9]+(\+[0-9]+)? \(([0-9a-f]{4,40})?\) for Windows x64$') { return $false }
  (Get-OldReadmeHashes) -contains (Get-OldHash ([Text.Encoding]::UTF8.GetBytes('Noted' + $text.Substring($at))))
}

# The relative paths (backslashes) that are Noted's own.
function Get-OldOwnFiles($Roots) {
  $own = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  foreach ($n in Get-OldFixedFiles) { [void]$own.Add($n) }
  $list = Join-Path $Roots.A 'installed-files.txt'
  if ([IO.File]::Exists($list)) {
    foreach ($line in [IO.File]::ReadAllLines($list)) { if ($line -and -not $line.StartsWith('#')) { [void]$own.Add($line.Trim()) } }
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

function Get-OldHoldBytes($Hold) { , $Hold.ReadAll() }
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

# Removes Noted's own files from the old copy $Folder and the folders that are
# then empty. Returns @{ Removed; Why }.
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
      if ($own.Contains($file.Relative)) { [void]$remove.Add(@{ Hold = $h; Relative = $file.Relative }) } else { $users = $true }
    }
    foreach ($file in @($files | Where-Object { -not (Test-OldProgram $_.Name) })) {
      if (-not $own.Contains($file.Relative)) { $users = $true; continue }
      if ($file.ReadOnly) { $readOnly = $true; continue }
      try {
        $h = Open-OldFile $file.Folder $file.Name $false
        [void]$holds.Add($h)
        if ((Test-OldGated $file.Relative) -and -not (Test-OldShippedBytes $file.Relative (Get-OldHoldBytes $h) $Roots)) { $users = $true; $h.Dispose(); continue }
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
  $copy = Join-OldPath $Roots.Local 'Noted\mcp\noted_mcp.exe'
  if (-not [IO.File]::Exists($copy)) { return [ordered]@{ result = 'none' } }
  $status = @{}
  $path = $null
  try {
    $source = Join-Path $Roots.A 'noted_mcp.exe'
    $version = Get-McpExpectedVersion -Exe $source -Pubspec ''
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
