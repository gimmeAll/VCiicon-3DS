<b>Description:</b>

<p>
VCiicon-3ds is a way to make Wii U Virtual Console-style 3DS banners (bootTvTex, and bootDrcTex if you want it) for title screen PNGs stored/placed in the ./screenshots folder.

Tried to make the 3DS equivalent of what a Wii U virtual console banner would look like. It auto-crops dual-screen screenshots, adds the game title with soft beveled depth around the text, and pulls the release year from 3dstdb.xml.

It spits out PNGs by default so they're way smaller for repos, or you can output Wii U-ready 24-bit TGAs instead. ImageMagick and Python 3 are the only dependencies other than Linux default dependencies. If the formatting sucks let me know as I am an idiot
</p>

<b>Instructions:</b>

<ol>
 <li>Find a good title screen PNG of your game (500x300 title screen or screenshot of entire 3ds viewport with title screen on the top, either works).</li>
 <li>Name it as "{TITLE} ({REGION}).png" (for example: Mario Kart 7 (USA).png) and put it in <code>./screenshots</code>.</li>
 <li>In the main folder directory, run <code>./vciicon-3ds.sh ./screenshots</code> (finished titles end up in <code>./output</code>).</li>
 <li>Optional flags to put before the command: <code>OUT_FORMAT=tga</code> (or <code>both</code>) for Wii U TGAs, <code>MAKE_DRC=1</code> to also make <code>bootDrcTex</code>, and <code>REGION_MODE=imports</code> or <code>all</code> if you want "Released in ..." text.</li>
</ol>

<b>Download Here:</b>

<b><a href="https://imagemagick.org/download/">ImageMagick</a></b><br>
<b><a href="https://www.gametdb.com/3DS/downloads">GameTDB 3DS Database (3dstdb.xml)</a></b>
