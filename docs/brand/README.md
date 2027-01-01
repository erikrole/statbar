# Monitor app icon

The [shared family design language](FAMILY.md) uses simple dimensional objects,
consistent lighting and individual color fields. The source filename retains
the target's technical name.

`StatBar.icon` is the editable Icon Composer source. Three wide, evenly spaced
bars sit on a matte navy display. The blue CPU, purple GPU and cyan network
bars echo the app's metric palette. The simple display and wider bars help
the shape read at 16 and 32 pixels. Dark appearance keeps the cobalt color
family with a deeper background and brighter bars.

Open the `.icon` document in Icon Composer to change artwork, materials, or
appearance overrides. The display and three bars are separate vectors with
explicit default and dark fills. Clear and tinted appearances use the system
renditions. Keep the shared square platform configuration.

`project.yml` includes the document as an app resource and sets
`ASSETCATALOG_COMPILER_APPICON_NAME` to `StatBar`. Run `xcodegen generate` after
project changes and retain the generated Xcode project. Xcode compiles
`Assets.car`, the fallback `StatBar.icns`, and the bundle icon metadata. The app's
existing menu bar presentation is independent of this application icon.

Check default, dark, Clear Light, Clear Dark, Tinted Light and Tinted Dark at
16 and 32 pixels in Icon Composer. Validate the compiled bundle metadata and
icon resources with a local Release build.
