# Urdu line reader

`urdu_lines.onnx` reads one line of printed Urdu (Nastaliq): the Urdu name and
father's name on a CNIC. `urdu_lines_chars.txt` is its list of letters.

It is **UTRNet-Small**, converted to ONNX and packed to 8-bit weights:

> Abdur Rahman, Arjun Ghosh, Chetan Arora. "UTRNet: High-Resolution Urdu Text
> Recognition In Printed Documents". ICDAR 2023.
> https://github.com/abdur75648/UTRNet-High-Resolution-Urdu-Text-Recognition

Licence: Creative Commons Attribution-NonCommercial 4.0 International
(CC BY-NC 4.0, http://creativecommons.org/licenses/by-nc/4.0/). It may be used
and shared for non-commercial purposes with this credit kept. It must not be
sold or used in a paid product.

Used by `lib/services/urdu_line_reader.dart`. Nothing is sent anywhere: the
file runs on the device.
