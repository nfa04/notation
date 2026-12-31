"""Makes assets/onnx/pick_token.onnx: the next token of a language model's scores, picked where the scores are (inside ONNX Runtime).

  python tool/make_pick_token.py

In: logits [batch 1, T, vocabulary] (float). Out: picked [2] (float): the token (the best of the last position, the first of equal
ones, as the Dart loop chose; exact as a float up to 2^24) and its log probability (its score minus the log-sum-exp of all). One
output, so that one call brings it over.
Why: the readers' token loops brought every score over to Dart (59,392 for GLM-OCR) to find the best one: about 7.5 ms a token on a
Ryzen 7 8845HS, on the screen's thread. With this model two numbers come over.
"""
import numpy as np
import onnx
from onnx import TensorProto, helper, numpy_helper

nodes = [
    helper.make_node('Constant', [], ['start'], value=helper.make_tensor('s', TensorProto.INT64, [1], [-1])),
    helper.make_node('Constant', [], ['end'], value=helper.make_tensor('e', TensorProto.INT64, [1], [2**62])),
    helper.make_node('Constant', [], ['axis'], value=helper.make_tensor('a', TensorProto.INT64, [1], [1])),
    helper.make_node('Constant', [], ['flat_shape'], value=helper.make_tensor('f', TensorProto.INT64, [1], [-1])),
    helper.make_node('Slice', ['logits', 'start', 'end', 'axis'], ['last']),
    helper.make_node('Reshape', ['last', 'flat_shape'], ['flat']),
    helper.make_node('ArgMax', ['flat'], ['token'], axis=0, keepdims=1),
    helper.make_node('ReduceMax', ['flat'], ['best'], axes=[0], keepdims=1),
    helper.make_node('ReduceLogSumExp', ['flat'], ['all'], axes=[0], keepdims=1),
    helper.make_node('Sub', ['best', 'all'], ['log_prob']),
    helper.make_node('Cast', ['token'], ['token_float'], to=TensorProto.FLOAT),
    helper.make_node('Concat', ['token_float', 'log_prob'], ['picked'], axis=0),
]
graph = helper.make_graph(
    nodes, 'pick_token',
    [helper.make_tensor_value_info('logits', TensorProto.FLOAT, [1, 'T', 'V'])],
    [helper.make_tensor_value_info('picked', TensorProto.FLOAT, [2])],
)
model = helper.make_model(graph, opset_imports=[helper.make_opsetid('', 17)], producer_name='notation')
model.ir_version = 8
onnx.checker.check_model(model)
onnx.save(model, 'assets/onnx/pick_token.onnx')
print('assets/onnx/pick_token.onnx', len(model.SerializeToString()), 'bytes')

# --- assets/onnx/pick_token_glm_bias.onnx: the same, for GLM-OCR, with the person's words (see lib/ink/glm_word_bias.dart) ---
# In: logits as above; bias_ids [K] (int64, no id twice) and bias_values [K] (float): added to those scores; end_boost [1] (float):
# added to the score of every token that ends a word (one that begins with something other than a letter of a word, see glmWordByte in
# glm_word_bias.dart, and the two end tokens). Out: picked [2], the best token of the biased scores and its log probability under the
# model's own scores (the bias steers, the confidence stays the model's).
GLM_ROWS, GLM_ORDINARY, GLM_ENDS = 59392, 59246, (59246, 59253)
BPE = {}  # the byte-level BPE alphabet: printable bytes stand for themselves, the rest for 256 + n
n = 0
for b in range(256):
    if 33 <= b <= 126 or 161 <= b <= 172 or 174 <= b <= 255:
        BPE[chr(b)] = b
    else:
        BPE[chr(256 + n)] = b
        n += 1

def word_byte(b):
    return 48 <= b <= 57 or 65 <= b <= 90 or 97 <= b <= 122 or b in (0x27, 0x2D) or b >= 0x80

pieces = open('test/fixtures/glm_ocr/vocab.txt', encoding='utf-8').read().split('\n')[:-1]
assert len(pieces) == GLM_ORDINARY, len(pieces)
ends = np.zeros(GLM_ROWS, dtype=np.uint8)
for i, piece in enumerate(pieces):
    first = BPE.get(piece[0]) if piece else None
    if first is not None and not word_byte(first):
        ends[i] = 1
for e in GLM_ENDS:
    ends[e] = 1

nodes = [
    helper.make_node('Constant', [], ['start'], value=helper.make_tensor('s', TensorProto.INT64, [1], [-1])),
    helper.make_node('Constant', [], ['end'], value=helper.make_tensor('e', TensorProto.INT64, [1], [2**62])),
    helper.make_node('Constant', [], ['axis'], value=helper.make_tensor('a', TensorProto.INT64, [1], [1])),
    helper.make_node('Constant', [], ['flat_shape'], value=helper.make_tensor('f', TensorProto.INT64, [1], [-1])),
    helper.make_node('Slice', ['logits', 'start', 'end', 'axis'], ['last']),
    helper.make_node('Reshape', ['last', 'flat_shape'], ['flat']),
    # the bias: zeros with the given values at the given ids, plus end_boost on the tokens that end a word
    helper.make_node('Mul', ['flat', 'zero'], ['zeros']),
    helper.make_node('ScatterElements', ['zeros', 'bias_ids', 'bias_values'], ['sparse'], axis=0),
    helper.make_node('Cast', ['word_ends'], ['ends_float'], to=TensorProto.FLOAT),
    helper.make_node('Mul', ['ends_float', 'end_boost'], ['ending']),
    helper.make_node('Add', ['flat', 'sparse'], ['partly']),
    helper.make_node('Add', ['partly', 'ending'], ['biased']),
    helper.make_node('ArgMax', ['biased'], ['token'], axis=0, keepdims=1),
    helper.make_node('Gather', ['flat', 'token'], ['chosen'], axis=0),
    helper.make_node('ReduceLogSumExp', ['flat'], ['all'], axes=[0], keepdims=1),
    helper.make_node('Sub', ['chosen', 'all'], ['log_prob']),
    helper.make_node('Cast', ['token'], ['token_float'], to=TensorProto.FLOAT),
    helper.make_node('Concat', ['token_float', 'log_prob'], ['picked'], axis=0),
]
graph = helper.make_graph(
    nodes, 'pick_token_glm_bias',
    [
        helper.make_tensor_value_info('logits', TensorProto.FLOAT, [1, 'T', GLM_ROWS]),
        helper.make_tensor_value_info('bias_ids', TensorProto.INT64, ['K']),
        helper.make_tensor_value_info('bias_values', TensorProto.FLOAT, ['K']),
        helper.make_tensor_value_info('end_boost', TensorProto.FLOAT, [1]),
    ],
    [helper.make_tensor_value_info('picked', TensorProto.FLOAT, [2])],
    initializer=[numpy_helper.from_array(ends, 'word_ends'), numpy_helper.from_array(np.zeros(1, dtype=np.float32), 'zero')],
)
model = helper.make_model(graph, opset_imports=[helper.make_opsetid('', 17)], producer_name='notation')
model.ir_version = 8
onnx.checker.check_model(model)
onnx.save(model, 'assets/onnx/pick_token_glm_bias.onnx')
print('assets/onnx/pick_token_glm_bias.onnx', len(model.SerializeToString()), 'bytes,', int(ends.sum()), 'tokens end a word')

# --- assets/onnx/log_prob_of.onnx: the log probability of given tokens (see TokenPicker.logProbOf) ---
# In: logits as above; ids [K] (int64). Out: log_probs [K] (float): the log probability of each id at the last position (its score minus the
# log-sum-exp of all). The dictionary re-pick of unsure words (lib/ink/glm_repick.dart) scores words it wants to try, token by token, and
# the picker above only knows the best token's. One call brings K numbers over instead of every score.
nodes = [
    helper.make_node('Constant', [], ['start'], value=helper.make_tensor('s', TensorProto.INT64, [1], [-1])),
    helper.make_node('Constant', [], ['end'], value=helper.make_tensor('e', TensorProto.INT64, [1], [2**62])),
    helper.make_node('Constant', [], ['axis'], value=helper.make_tensor('a', TensorProto.INT64, [1], [1])),
    helper.make_node('Constant', [], ['flat_shape'], value=helper.make_tensor('f', TensorProto.INT64, [1], [-1])),
    helper.make_node('Slice', ['logits', 'start', 'end', 'axis'], ['last']),
    helper.make_node('Reshape', ['last', 'flat_shape'], ['flat']),
    helper.make_node('ReduceLogSumExp', ['flat'], ['all'], axes=[0], keepdims=1),
    helper.make_node('Gather', ['flat', 'ids'], ['chosen'], axis=0),
    helper.make_node('Sub', ['chosen', 'all'], ['log_probs']),
]
graph = helper.make_graph(
    nodes, 'log_prob_of',
    [
        helper.make_tensor_value_info('logits', TensorProto.FLOAT, [1, 'T', 'V']),
        helper.make_tensor_value_info('ids', TensorProto.INT64, ['K']),
    ],
    [helper.make_tensor_value_info('log_probs', TensorProto.FLOAT, ['K'])],
)
model = helper.make_model(graph, opset_imports=[helper.make_opsetid('', 17)], producer_name='notation')
model.ir_version = 8
onnx.checker.check_model(model)
onnx.save(model, 'assets/onnx/log_prob_of.onnx')
print('assets/onnx/log_prob_of.onnx', len(model.SerializeToString()), 'bytes')
