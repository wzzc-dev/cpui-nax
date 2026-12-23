/* Stub FreeType symbols used when the system static libraries are not
 * installed. scripts/nax.sh compiles this into build/links/freetype_stub.a
 * so the [links] entries in package.toml always resolve; every entry
 * point returns an error, which makes core/font_ft.x report the backend
 * unavailable and text rendering fall back to the built-in bitmap font.
 * Build/test never fail because of missing system static libraries.
 */
int FT_Init_FreeType(void **library) { (void)library; return 1; }
int FT_New_Face(void *library, const char *filepath, long face_index, void **aface) {
    (void)library; (void)filepath; (void)face_index; (void)aface; return 1;
}
int FT_Set_Pixel_Sizes(void *face, unsigned int width, unsigned int height) {
    (void)face; (void)width; (void)height; return 1;
}
int FT_Load_Char(void *face, unsigned long char_code, int load_flags) {
    (void)face; (void)char_code; (void)load_flags; return 1;
}
int FT_Render_Glyph(void *slot, int render_mode) { (void)slot; (void)render_mode; return 1; }
unsigned int FT_Get_Char_Index(void *face, unsigned long char_code) {
    (void)face; (void)char_code; return 0;
}
int FT_Done_Face(void *face) { (void)face; return 0; }
int FT_Done_FreeType(void *library) { (void)library; return 0; }
