<div align="center">

<img src="docs/images/hero.png" alt="BeautyCam: a camera with live beauty effects, with the Beauty panel open on an iPhone" width="800">

<br><br>

<a href="#run-it-on-your-iphone"><img src="https://img.shields.io/badge/Get_it_on_your_iPhone-B0457F?style=for-the-badge&logo=apple&logoColor=white" alt="Get it on your iPhone" height="44"></a>

iOS 18 or later · iPhone and iPad · English and Spanish · Free and open source

</div>

## Features

- **Live beauty:** smooth and lighten skin, slim the face, enlarge the eyes and blur the background. Each has its own
  slider, and **Compare** shows before and after side by side.
- **A full camera:** Photo, Portrait, Video, Slo-mo, Time-lapse and Cinematic, with zoom, flash, timer, exposure,
  Live Photos, ProRAW, grid and level. What you see depends on what your device supports.
- **Portraits you can edit later:** Portrait photos show their blur and the Portrait label in the Photos app from the start. There, tap Edit, then Revert to remove it,
  or to choose a different blur with Portrait.
- **Your last shot:** tap the picture beside the modes to see, share or delete what you just took.
- **Feels at home:** the layout follows the camera style of iOS 18, 26 and 27.
- **Quick to open:** from the Lock Screen, Control Center, Action button, Camera Control or Shortcuts.
- **Fits groups:** on iPhones with a wide square front camera, the picture widens as more people join.
- **Private by design:** everything is processed on your device. See the [privacy policy](docs/PRIVACY.md).

## Try it in the simulator

You need a Mac with Xcode 26 or later. No Apple account is needed.

1. Clone the repository and open `BeautyCam.xcodeproj`.
2. Choose an iPhone simulator and press <kbd>⌘</kbd> <kbd>R</kbd>.

The simulator has no camera. To use a picture instead, open **Product > Scheme > Edit Scheme > Run > Arguments** and add the
environment variable `BEAUTYCAM_SAMPLE` with the full path of `docs/images/sample.jpg`.

## Run it on your iPhone

A free Apple Account is enough.

1. In Xcode, sign in under **Settings > Accounts**.
2. Copy the settings template:

   ```sh
   cp Config/Local.example.xcconfig Config/Local.xcconfig
   ```

3. In `Config/Local.xcconfig`, set your team ID and a bundle ID of your own. Git ignores this file.
4. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode**.
5. Connect the iPhone, choose it in Xcode and press <kbd>⌘</kbd> <kbd>R</kbd>. The first time, trust yourself in
   **Settings > General > VPN & Device Management**.

Apps signed with a free account stop opening after 7 days. Run it from Xcode again, or let
[your Mac renew it](docs/DEVELOPMENT.md#renew-free-signing).

## More

- [Development guide](docs/DEVELOPMENT.md): how the project is organized, testing and automatic renewal
- [Distribution guide](docs/DISTRIBUTION.md): the App Store, TestFlight and other ways to share the app

## Contributing

Issues and pull requests are welcome. Press <kbd>⌘</kbd> <kbd>U</kbd> to run the tests before opening a pull request against `main`.

## License

Released under the [MIT License](LICENSE). Not affiliated with or endorsed by Apple, or by any other app with a similar name.
