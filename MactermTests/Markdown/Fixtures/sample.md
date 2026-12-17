# Sample document

A paragraph with **bold**, *italic*, ~~deleted~~, `inline code`, a [web link](https://example.com), an autolink https://github.com, a [relative link](other.md), an [anchor](#tables) and a footnote[^1]. Emoji: :rocket: and 🚀. Keys: <kbd>⌘</kbd> <kbd>F</kbd>.

## Lists

- First
  - Nested
    - Nested again
- Second

1. One
2. Two

- [x] Done task
- [ ] Open task

## Quotes and alerts

> A block quote with `code`.
>
> > A nested quote.

> [!NOTE]
> Useful information that users should know.

> [!WARNING]
> Urgent information that needs attention.

## Tables

| Feature | Status | Size |
|:--------|:------:|-----:|
| Nested projects | yes | 384 KB |
| Remote host with `ssh` | **yes** | 224 KB |
| A cell with a longer text that has to wrap when the window is narrow | no | 1 KB |

## Code

```swift
struct Pane: Identifiable {
    let id: UUID
    // The name of the session.
    var title = "zsh"
    func run(_ command: String) -> Int { command.count + 42 }
}
```

```
a long line with no language: 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789 0123456789
```

## Images and video

![A picture](picture.png)

<img src="picture.png" width="200" alt="A small picture">

<video src="clip.mp4" controls muted width="560"></video>

<video src="clip.webm" controls muted width="280"></video>

## Details

<details open>
<summary>Open section</summary>

Text inside, with a list:

- item

</details>

<details>
<summary>Closed section</summary>

Hidden text.

</details>

---

[^1]: The text of the footnote.
