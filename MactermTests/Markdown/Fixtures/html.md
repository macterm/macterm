<h1 align="center">HTML in a README</h1>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="missing.png">
    <img src="picture.png" width="160" alt="In a picture element">
  </picture><br>
  <sub>A caption with <b>bold</b>, H<sub>2</sub>O and x<sup>2</sup></sub>
</p>

<div align="center">

**Markdown** in a centered `div`, with <mark>marked</mark>, <ins>inserted</ins> and <font color="red">old font</font> text.

</div>

<details>
<summary><b>Steps</b> with <code>code</code></summary>

```sh
brew install macterm
```

<details open><summary>Nested</summary>

| A | B |
|---|---|
| 1 | 2 |

</details>

</details>

<table><tr><th>Left</th><th>Right</th></tr><tr><td><img src="picture.png" width="120"></td><td>Text<ul><li>a list</li><li>in a cell</li></ul></td></tr><tr><td colspan="2">A wide cell</td></tr></table>

An <unknown-tag attr="x">unknown tag</unknown-tag> and a comment.<!-- hidden -->

<script>alert(1)</script>
<style>p { color: red }</style>
<iframe src="https://example.com"></iframe>

<dl><dt>Term</dt><dd>Its text</dd></dl>

<video width="300"><source src="clip.mp4" type="video/mp4"></video>

Press <kbd>Control</kbd>+<kbd>C</kbd>. A line.<br/>The next line. 3 < 4 && 5 > 2.

1. One

   ```js
   const a = "in a list"
   ```

   > A quote in a list

2. Two
