# Create a portable preview with the same view code and a local fixture adapter.
assets = Path.expand("../priv/console", __DIR__)
read = fn file -> File.read!(Path.join(assets, file)) end

File.write!(List.first(System.argv(), "Symphony-Demo.html"), """
<!doctype html>
<html lang="en"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'none'">
<title>Symphony · Session console demo</title>
<style>#{read.("console.css")}</style>
</head><body>
<main id="console"></main>
<script>#{read.("console.js")}</script>
<script>#{read.("demo.js")}</script>
</body></html>
""")
