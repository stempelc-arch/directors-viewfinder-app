# Directors Viewfinder v1 — Free Beta Installation

This ZIP contains the complete Xcode source for Directors Viewfinder v1. It
contains the bundled **Independence Day (1996)** demo project with 35 demo
frames. It does not contain the owner's projects, captures, app database, or
other personal app data.

## What you need

- A Mac with Xcode 16 or newer
- An iPhone or iPad running iOS/iPadOS 18 or newer
- A free Apple Account
- A USB cable for the first installation

No paid Apple Developer membership is required. Apps signed with a free
Personal Team normally expire after seven days, so you will need to reconnect
the device and run the project from Xcode again each week.

## 1. Open the project

1. Unzip the source package.
2. Open `DirectorsViewfinder.xcodeproj` in Xcode.
3. If Xcode asks whether to trust the project, review the prompt and choose
   **Trust & Open**.
4. In Xcode, open **Xcode > Settings > Accounts**, press **+**, and sign in with
   your Apple Account if it is not already listed.

## 2. Give this copy unique identifiers

Apple requires every independently signed copy to use identifiers belonging to
the person signing it. First choose a unique base identifier using only
letters, numbers, dots, and hyphens. For example:

    com.samlee.DirectorsViewfinder

Do not use the literal `com.samlee` example if someone else may already be
using it. Use your own name or another unique prefix.

1. Select the blue **DirectorsViewfinder** project in the navigator.
2. Select the **DirectorsViewfinder** app target, then **Signing & Capabilities**.
3. Change **Bundle Identifier** to your unique base identifier.
4. Select the **SlateWidget** target and set its Bundle Identifier to your base
   identifier followed by `.SlateWidget`, for example:

       com.samlee.DirectorsViewfinder.SlateWidget

5. Choose **Find > Find and Replace in Project** and replace every occurrence
   of:

       group.com.colby.DirectorsViewfinder

   with `group.` followed by your base identifier, for example:

       group.com.samlee.DirectorsViewfinder

   Confirm the replacement appears in the app and widget entitlement files as
   well as the two shared Swift files.

## 3. Select your free signing team

1. Return to the DirectorsViewfinder target's **Signing & Capabilities** tab.
2. Enable **Automatically manage signing** and select your Personal Team.
3. Select the **SlateWidget** target and choose the same Personal Team.
4. Wait for Xcode to finish creating its local provisioning profiles.

If Xcode reports that your Personal Team cannot provision App Groups, remove
the **App Groups** capability from both the DirectorsViewfinder and SlateWidget
targets. The core app and Independence Day demo will still work, but the Home
Screen slate widget will not share project data with the app.

The CameraCaptureExtension target is intentionally not embedded in this free
build because Apple's locked-camera entitlement requires additional approval.

## 4. Install on your device

1. Connect the iPhone or iPad to the Mac and unlock it.
2. Tap **Trust** if the device asks whether to trust the Mac.
3. At the top of Xcode, select the connected device as the run destination.
4. Press the **Run** button or press **Command-R**.
5. If the device requests Developer Mode, follow its on-screen instructions,
   restart when prompted, then run the project again from Xcode.

The first launch creates only the Independence Day demo project. Allow Camera,
Location, Photos, and Local Network access as needed for the features you want
to test.

## Troubleshooting

### “Bundle identifier is unavailable”

Choose a more unique base identifier and update the Bundle Identifier fields
for both targets. Update the shared app-group value to match, then let Xcode
retry.

### Signing still shows the original developer's team

Select your Personal Team again for both the DirectorsViewfinder and
SlateWidget targets. Do not request or use the original developer's Apple
Account or signing certificate.

### The app stopped opening after seven days

Connect the device to the Mac, open this project, select the device, and press
Command-R again. This is an Apple limitation on free Personal Team signing.

### The camera preview is black in Simulator

Camera capture requires a physical iPhone or iPad. The Simulator can open the
project and demo gallery but cannot provide the real camera experience.
