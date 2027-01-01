// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What programs put on the clipboard as HTML, written for these tests in the
// form each program uses.

/// Chrome on Windows and Android: the part of a page, styles written out.
const browserHtml = '''
<html>
<body>
<!--StartFragment--><h2 style="color: rgb(0, 0, 0); font-family: Arial; font-weight: 700;">Bathroom&nbsp;plan</h2>
<p style="color: rgb(0, 0, 0); font-size: 16px; font-weight: 400; background-color: rgb(255, 255, 255);">Order
the <strong>tiles</strong> and the <a href="https://example.com/grout?a=1&amp;b=2"><em>grout</em></a> today.</p>
<ul><li>Tiles<ul><li>60 &times; 30 cm</li><li>white</li></ul></li><li><p>Grout</p></li></ul>
<ol start="1"><li>Measure</li><li>Cut</li></ol>
<blockquote><p>Measure twice.</p></blockquote>
<pre class="hl"><code><span class="k">let</span> a = 1;
  if (a &lt; 2) run();
</code></pre>
<hr>
<table><thead><tr><th>Room</th><th>Size</th></tr></thead><tbody><tr><td>Bath</td><td>6 m²</td></tr></tbody></table>
<figure><img src="https://example.com/plan.png" alt="Plan of the bath"></figure><!--EndFragment-->
</body>
</html>''';

/// Word: MsoNormal paragraphs, and lists as paragraphs with their bullet
/// written out.
const wordHtml = '''
<html xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:w="urn:schemas-microsoft-com:office:word">
<head><meta http-equiv=Content-Type content="text/html; charset=utf-8">
<!--[if gte mso 9]><xml><w:WordDocument><w:View>Normal</w:View></w:WordDocument></xml><![endif]-->
<style>
<!-- /* Style Definitions */
 p.MsoNormal {margin:0cm; font-size:11.0pt;}
@list l0:level1 {mso-level-number-format:bullet;}
-->
</style></head>
<body lang=EN-GB style='tab-interval:36.0pt'>
<!--StartFragment-->
<p class=MsoTitle>Quote<o:p></o:p></p>
<h2>Work<o:p></o:p></h2>
<p class=MsoNormal>Remove the <b style='mso-bidi-font-weight:normal'>old</b>
floor &#8211; &#147;all&#148; of it.<o:p></o:p></p>
<p class=MsoNormal><o:p>&nbsp;</o:p></p>
<p class=MsoListParagraphCxSpFirst style='text-indent:-18.0pt;mso-list:l0 level1 lfo1'><![if !supportLists]><span
style='font-family:Symbol'><span style='mso-list:Ignore'>·<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp;&nbsp;
</span></span></span><![endif]>Tiles<o:p></o:p></p>
<p class=MsoListParagraphCxSpMiddle style='margin-left:72.0pt;mso-list:l0 level2 lfo1'><![if !supportLists]><span
style='font-family:"Courier New"'><span style='mso-list:Ignore'>o<span>&nbsp;&nbsp;</span></span></span><![endif]>White<o:p></o:p></p>
<p class=MsoListParagraphCxSpLast style='text-indent:-18.0pt;mso-list:l0 level1 lfo1'><![if !supportLists]><span
style='mso-list:Ignore'>·<span>&nbsp;&nbsp;</span></span><![endif]>Grout<o:p></o:p></p>
<p class=MsoListParagraph style='mso-list:l1 level1 lfo2'><![if !supportLists]><span><span
style='mso-list:Ignore'>1.<span>&nbsp;&nbsp;</span></span></span><![endif]>Measure<o:p></o:p></p>
<p class=MsoListParagraph style='mso-list:l1 level1 lfo2'><![if !supportLists]><span><span
style='mso-list:Ignore'>2.<span>&nbsp;&nbsp;</span></span></span><![endif]>Cut<o:p></o:p></p>
<table class=MsoTableGrid border=1 cellspacing=0 cellpadding=0>
 <tr style='mso-yfti-irow:0'>
  <td width=301 valign=top><p class=MsoNormal>Item<o:p></o:p></p></td>
  <td width=301 valign=top><p class=MsoNormal><b>Price<o:p></o:p></b></p></td>
 </tr>
 <tr>
  <td width=301><p class=MsoNormal>Tiles<o:p></o:p></p></td>
  <td width=301><p class=MsoNormal>&euro;120<o:p></o:p></p></td>
 </tr>
</table>
<p class=MsoNormal>See <span class=MsoHyperlink><a href="https://example.com/">the shop</a></span><o:p></o:p></p>
<!--EndFragment-->
</body>
</html>''';

/// Excel, as the "HTML Format" of Windows: a header, and the fragment inside the
/// table.
const excelHtml =
    'Version:1.0\r\nStartHTML:0000000105\r\nEndHTML:0000000900\r\nStartFragment:0000000400\r\nEndFragment:0000000850\r\n\r\n'
    '''
<html xmlns:x="urn:schemas-microsoft-com:office:excel">
<head><style>
<!--table {mso-displayed-decimal-separator:"\\.";}
.xl65 {font-weight:700;}
-->
</style></head>
<body link=blue>
<table border=0 cellpadding=0 cellspacing=0 width=128 style='border-collapse:collapse'>
<!--StartFragment-->
 <col width=64 span=2 style='width:48pt'>
 <tr height=20 style='height:15.0pt'>
  <td height=20 width=64>Item</td>
  <td width=64>Price</td>
  <td></td>
 </tr>
 <tr height=20>
  <td height=20 class=xl65><b>Tiles</b></td>
  <td align=right>120.50</td>
  <td>total</td>
 </tr>
 <tr height=20>
  <td height=20>Grout</td>
  <td></td>
  <td></td>
 </tr>
<!--EndFragment-->
</table>
</body>
</html>\u0000''';

/// Google Docs: a <b> of normal weight around everything, marks as styles, a
/// nested list beside its item, check lists by role.
const googleDocsHtml = '''
<meta charset='utf-8'><meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1"><h1 dir="ltr" style="line-height:1.38;"><span style="font-size:20pt;font-weight:400;white-space:pre-wrap;">Plan</span></h1><p dir="ltr"><span style="font-weight:400;font-style:normal;text-decoration:none;white-space:pre-wrap;">Some </span><span style="font-weight:700;font-style:normal;">bold</span><span style="font-weight:400;"> and </span><span style="font-weight:400;font-style:italic;">italic</span><span style="font-weight:400;"> words, </span><a href="https://example.com/x" style="text-decoration:none;"><span style="color:#1155cc;font-weight:400;text-decoration:underline;">a link</span></a><span style="font-weight:400;">.</span></p><br /><ul style="margin-top:0;"><li dir="ltr" aria-level="1"><p dir="ltr" role="presentation"><span style="font-weight:400;">One</span></p></li><ul><li dir="ltr" aria-level="2"><p dir="ltr"><span>Nested</span></p></li></ul></ul><ul><li dir="ltr" role="checkbox" aria-checked="true" aria-level="1"><img src="data:image/png;base64,AAAA" alt="" role="presentation"/><p dir="ltr"><span>Done</span></p></li><li dir="ltr" role="checkbox" aria-checked="false"><p><span>Open</span></p></li></ul></b><br class="Apple-interchange-newline">''';
