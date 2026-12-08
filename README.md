# Canister Upload

Canister Upload is a macOS app that imports Canister tape inventory exports and uploads their file listings to physical media records in freispace.

## Requirements

- macOS 14 or later
- Swift 5.9 or later to build from source
- A freispace API key for the Demo or Production environment you want to use

## Build and run

Run the app from the repository root with `swift run`.

To build a signed app bundle, run `./build-app.sh`. The bundle is written to `.build/Canister Upload.app`. The script defaults to the freispace GmbH Developer ID signing identity. To use a different certificate-backed identity available in your Keychain, run `CODESIGN_IDENTITY="Your signing identity" ./build-app.sh`.

## Upload an inventory

1. Open **Settings**, select **Demo** or **Production**, and enter your freispace API key. The app stores the key in macOS Keychain.
2. Click **Add Files…** and select one or more Canister `.txt` exports.
3. Choose an existing physical media record for each tape. To create a record, select an active asset type in **Settings**, then choose **Create New** for the tape.
4. Review the destinations, click **Upload**, and confirm. The app updates the inventory, capacity, and occupied space for each destination. Rounded export sizes are uploaded as decimal byte estimates.

## Tests

Run `./test.sh` from the repository root. The tests use a [synthetic export](Tests/CanisterUploadTests/Fixtures/sample-export.txt) and mock freispace API requests.

## License

[MIT](LICENSE)
