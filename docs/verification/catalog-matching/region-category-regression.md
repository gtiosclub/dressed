# Region category regression

A physical-iPhone report described jeans recommendations for all three regions after Camera → upload photo. The deployed matcher returned a shirt, denim and sneakers for the corresponding crops from the supplied image. It did not return the first catalog entries. User image bytes and crops remain outside the repository.

`OnDeviceGarmentRegions` previously replaced every pose-derived category with the general image classifier's suggestion. A regression test supplying a high-confidence pants suggestion to upper/lower/shoe regions reproduced all three becoming pants. This establishes a failure path; it does not establish the exact classifier outputs on the reporting phone.

Classification now refines only compatible categories: upper permits tops/outerwear/dresses, lower permits pants/skirts/dresses, shoes permits shoes, and head permits accessories. Neighboring garment pixels cannot change an upper or shoe region into pants. Compatible jacket and skirt refinements remain covered.

The failing regression was run before the change. All 17 recognition and remote matcher tests passed afterward in a signed simulator build. Physical-device acceptance remains outstanding. Existing persisted drafts retain earlier suggestions; start a fresh upload after rebuilding to test the fix.
