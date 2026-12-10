# Gizlet for macOS

Read `README.md` for the layout, build commands and design decisions before changing code.

- Installs replace by app ID. Installing a package whose app ID is already installed replaces it, wherever the installed copy came from: the same Store repository, another one, a renamed repository or a file, on this Mac, on a card or on a handheld over Wi-Fi. Every profile keeps its saves and data of the app, and the install overwrites its origin record (`io.gizlet.store-origin`, a card's or handheld's `device/store/origins.json`), which only says where the installed copy came from so updates and the channel know which Store entry to ask. Do not add repository-ownership or same-ID conflict checks to installs, and do not report their absence in review. An update still replaces only the copy it was found for.
- Installs, updates and uninstalls never delete or mix a profile's saves, favorites or preferences.
