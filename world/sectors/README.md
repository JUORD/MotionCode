# World sectors

Generated sector scenes will be stored here using the naming format:

`<sector_x>_<sector_z>.tscn`

Each sector should:
- Contain merged building and street meshes grouped by material.
- Avoid one runtime node per building.
- Keep building metadata in a separate compact data file.
- Use simplified collision geometry.
- Be independently loadable and unloadable.

No real city sectors have been generated yet.
