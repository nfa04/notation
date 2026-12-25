mkdir -p /content/models/glm_ocr /content/models/texteller; cd /content/models
H=https://huggingface.co/nfa04/glm-ocr-onnx/resolve/main
for f in vision.onnx text.onnx embeddings.bin; do curl -sSfL -o glm_ocr/$f $H/$f & done
G=https://github.com/nfa04/texteller-onnx-8bit/releases/download/onnx-files
for f in encoder.onnx decoder.onnx; do curl -sSfL -o texteller/$f $G/$f & done
wait
sha256sum -c <<S
e4565d57d7714b0b180718d8bb0a58d59fe7a68486028fe2fa774ce994f0f03a  glm_ocr/vision.onnx
1c886fa00f1b62c3a58728cadc49718c44fb046dca4e12171c1734cec9f00a41  glm_ocr/text.onnx
9f74c48b8b5a645fbc438f2ee3c317a2102948149ff1deb3dfc678675b8094d5  glm_ocr/embeddings.bin
8ea8a061533b7fd8fbb746b0bd9ddd8d26d324fe07647dcf9059ddd07c2d77c4  texteller/encoder.onnx
ba01e6781c1acf48781e838433c185e71feccae11f40d84ee2a46ecca7ec5ad9  texteller/decoder.onnx
S
echo MODELS_DONE $?
