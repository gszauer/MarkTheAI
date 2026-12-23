# Mark for iPhone and iPad

Mark keeps a local Markdown notebook. Chat and Talk use a fine-tuned Granite model to read and edit notes. The Notes tab also works as a Markdown editor. The app uses SwiftUI, Core ML, llama.cpp and whisper.cpp.

This is the source for version 1.0, build 46. The deployment target is iOS 18. The project includes its native XCFrameworks, tokenizers, artwork, fonts and [third-party notices](Resources/Licenses/NOTICE.txt).

## Build

Open `Mark.xcodeproj` in Xcode and select the Mark scheme. Use an Apple silicon simulator or set your own signing team and bundle identifiers for a device. The checked-in project is ready to build. The optional `project.yml` is the XcodeGen source.

```sh
xcodebuild -project Mark.xcodeproj -scheme Mark -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## Model files

The project compiles without the model weights. Inference requires the following files and directories under `Resources/Models/`. Xcode copies the folder into the app at build time. Rebuild after adding the models.

| Path | Source |
| --- | --- |
| `Mark-1.6B-Q8.gguf` | Mark-1.6B, run 794. Use the Model Weights link on [the project page](https://markthe.ai/). The release revision is listed in the notices. |
| `whisper-small.en-q8.bin` | [Whisper small.en Q8](https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small.en-q8_0.bin). Save it with the name on the left. |
| `Meaning.mlmodelc/` | [Granite Embedding 30M English](https://huggingface.co/ibm-granite/granite-embedding-30m-english/tree/9b5b096411652ec1189c68fcfb90d0a82c5b45af) compiled for Core ML. See [the tokenizer and input tensors](Sources/Meaning.swift). |
| `Stickers.mlmodelc/` | Mark-Stickers compiled for Core ML. The [converter](Tools/convert_stickers.py) takes a checkpoint directory and a destination model package. |

To convert a downloaded Mark checkpoint with llama.cpp, use its `convert_hf_to_gguf.py` with `--outtype q8_0 --model-name Mark-1.6B --outfile Mark-1.6B-Q8.gguf`. Compile Core ML packages with `xcrun coremlcompiler compile`. Compare the installed weights to the release hashes with `(cd Resources/Models && shasum -a 256 -c SHA256SUMS)`. Converter versions can affect binary output.

## Tests and debugging

Run `Tools/generate-test-audio.sh` on macOS to create speech fixtures for XCTest, then use Product → Test. Inference tests require the models. The audio samples are generated locally.

The Debug configuration supports an optional local report receiver. Run `python3 debugserver.py --config Resources/Reporting/receiver.json` before building Debug to pair a development device. Reports can contain notebook contents. Keep the pairing file and reports private. Release excludes reporting and the local network permission.

## Repository branches

| Branch | Contents |
| --- | --- |
| `main` | iOS and iPadOS app source |
| `gh-pages` | Static website for markthe.ai |
| `Mark500` | 550 notebook conversations and their scoring code |
| `MarkEx` | 113 regression tests derived from field failures |
| `Brulion` | English benchmark adapter, fixtures and grader for 701 tasks |
