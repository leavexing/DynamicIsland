DynamicIsland uses [MediaRemoteAdapter](https://github.com/ungive/mediaremote-adapter), revision 9e9dcbe4f05e322a35e818c256b3e960c3a74f28.
Copyright (c) 2025 Jonas van den Berg and contributors. BSD 3-Clause license, included in LICENSE and in the app resources.
The app builds the adapter locally for both architectures. Its standalone test client is not bundled.

Local changes in src/adapter/send.m, src/adapter/seek.m, src/adapter/commands.h and src/adapter/stream.m verify the host and target
processes, support PID-checked players without a command list, and stop the stream
when its host quits. The upstream license applies to the included source.
