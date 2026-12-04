1. Refactoring suggestion: all unreal game functions are wrapped into execution by string name. However as the global context is always shared because of lua engine implementation it is not necessary to search these functions by string. Just use actual functions.
2. Refactoring notice (However you can use your implementations to mock game functions behavior for tests):
  - vector.v2(x, y) matches wl_make_vector (x, y, z) (just set z axis to 0 because it's not used in this case)
  - vector.add2(a, b) matches wl_vector_add (vectorA, vectorB)
  - vector.sub2(a, b) matches wl_vector_subtract (vectorA, vectorB)
  - vector.scale2(a, s) matches wl_vector_multiply (vectorA, numB)
  - vector.dot2(a, b) matches wl_vector_dot (vectorA, vectorB) (because z axis will be always 0 for 2D vectors)
  - vector.cross2(a, b) matches wl_vector_cross (vectorA, vectorB) (because z axis will be always 0 for 2D vectors)
  - vector.len2(a) matches wl_vector_length (vector)
  - vector.norm2(a) matches wl_vector_normalize (vector) (Normalizes the given vector 'vector', meaning the direction will remain the same, but the length of the vector will be exaclty 1 centimeter)
  - same suggestions for 3D vectors
3. Passing api = _G as option is redundant because global context is shared between all scripts in the game
