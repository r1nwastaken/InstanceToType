# Instance To Type

A Roblox Studio plugin that turns the objects you select into a Luau type.

![A car in Explorer next to the type made from it](screenshots/1-cover.png)

Select several similar objects and you get **one type that fits all of them**. Whatever some of them
lack is marked with `?`, with a comment that says which ones:

```lua
export type Car = Model & {
	Body: Folder & {
		Door: Part?, -- missing in Car2
	},
	Spoiler: (Folder & {
		Wing: Part,
	})?, -- missing in Car2, Car3
}
```

![Three selected cars and the one type that fits all of them](screenshots/2-one-type-for-all.png)

With the type in your script, Studio suggests the names of your own objects:

![Autocomplete suggesting FrontLeft and FrontRight after car.Wheels.](screenshots/3-autocomplete.png)

## How to use

![Select objects, press the button, then Select All and Ctrl+C](screenshots/4-how-to-use.png)

1. Select one or more objects in Explorer.
2. Press **Convert Instance To Type** in the Plugins tab.
3. In the window that opens, click **Select All**, then press Ctrl+C (Cmd+C on Mac). Press Esc to close it.

> **Got JSON instead of a type?** Then the window wasn't active. Studio doesn't let plugins make their own window
> active, so until you click in it, Ctrl+C copies the object selected in Explorer, as JSON. Click **Select All** first.

In the window you can also:

- **Search:** give "Instance To Type: Search" a shortcut in File > Customize Shortcuts, then press it. Enter goes to the
  next match and Shift+Enter to the previous one. Don't use Ctrl+F, that's Studio's own search.
- **Go to a type:** Ctrl+click its name to jump to the line that defines it.
- **Copy a very long type:** Studio can't copy 200,000 characters or more at once, so the type is split into parts.
  Click **Select 1 of ...** and copy it, then do the same with the next ones, and paste them one after another.

## Settings

| Setting | What it does |
|---|---|
| Close the window with Esc | Closes the window with the type when you press Esc in it |
| Create ModuleScript in Lighting | Puts the type in a new ModuleScript instead of opening the window |
| Explain optional types | Writes the `-- missing in ...` comments |
| Include attributes | Adds a separate type for each object that has attributes |
| Show tips | Ends messages in Output with a tip on how to change or turn them off |
| Split nested types | Gives every object with children its own named type |
| Use export | Writes `export type` instead of `type` |
| Duplicate names, Names without Latin letters or digits, Very large file | Whether Output tells you about these, and whether they stop the conversion |
| Name case | PascalCase, camelCase, snake_case, UPPER_SNAKE_CASE or lowercase |

![The same car with Split nested types off and on](screenshots/5-settings.png)

## Good to know

- When a parent has several children with the same name, only the first one is used.
- A child named like a property of its parent, such as a `Size` label inside a Frame, is still written
  down, but `frame.Size` gives you the property. Use `FindFirstChild` or rename the child.
- The type is a snapshot. Convert again after you change the objects.

## Performance

![A type with 1,442 lines made from 1,220 objects](screenshots/6-big-models.png)

Measured in Roblox Studio on a Ryzen 5 5600X with `tests/benchmark.luau`.

**Making the type.** The time grows evenly with the number of objects, at about 200,000 objects per second:

| Objects inside the selected one | Time |
|---|---|
| 100 | 0.5 ms |
| 1,000 | 5.4 ms |
| 10,000 | 51 ms |
| 50,000 | 270 ms |

Merging similar objects is even faster per object. Here each car has 20 objects:

| Cars merged into one type | Time |
|---|---|
| 10 | 0.3 ms |
| 100 | 2.4 ms |
| 1,000 | 24 ms |

"Split nested types" adds about 15%. "Include attributes" roughly doubles the time when every object has one.

**Using the window.** This is the plugin's own work, without the time Studio takes to draw the next frame:

| Action | 19,000 characters | 193,000 characters |
|---|---|---|
| Open | 7.5 ms | 45 ms |
| Scroll by a page | 0.06 ms | 0.07 ms |
| Search | 0.3 ms | 0.8 ms |
| Go to the next match | 0.2 ms | 0.2 ms |
| Go to a type | 0.1 ms | 0.2 ms |

## Project layout

| File | What it does |
|---|---|
| `src/init.server.luau` | Toolbar buttons, messages and the whole conversion from click to result |
| `src/Converter.luau` | Turns instances into type code |
| `src/Names.luau` | Turns object names into valid Luau names |
| `src/InstanceReader.luau` | Reads instances without errors |
| `src/MissingComment.luau` | Writes the `-- missing in ...` comments |
| `src/ClassData.luau` | Generated list of Roblox classes and their parents |
| `src/Settings.luau` | All settings and their defaults |
| `src/OutputWindow.luau`, `src/SettingsWindow.luau` | The two windows |
| `src/CodeView.luau` | Shows code of any length, with line numbers that aren't copied, and jumps to types |
| `src/SearchBar.luau` | The search in that window |
| `src/Ui.luau`, `src/Theme.luau` | Building blocks and colors for the windows |

## Development

Install [Rokit](https://github.com/rojo-rbx/rokit), then run `rokit install` in this folder.

```sh
rojo build -o InstanceToType.rbxm   # build the plugin
stylua src tests                    # format the code

lune run tests/converter.luau       # exact results
lune run tests/fuzz.luau            # thousands of random objects
lune run tests/stress.luau          # very large and very deep objects
lune run tests/plugin.luau          # the whole plugin in a fake Studio, with memory leak checks
lune run tests/benchmark.luau       # speed; its first lines explain how to run it in Studio
```

To add classes from a Roblox update, download `globalTypes.d.luau` from
[luau-lsp](https://github.com/JohnnyMorganz/luau-lsp) and run
`python tools/generate-class-data.py globalTypes.d.luau`.

## License

[MIT](LICENSE)
