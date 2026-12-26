use std::fs;

use crate::api::mobi::get_app_media_dir;

#[test]
fn app_media_dir_uses_caller_cache_dir_instead_of_hardcoded_android_path() {
    let base = std::env::temp_dir().join(format!(
        "ferrous_mobi_cache_test_{}",
        std::process::id()
    ));
    let book_path = "/data/user/10/com.juansofly.ferrous/files/books/sample.mobi";
    let resolved = get_app_media_dir(book_path, base.to_str());

    assert!(resolved.starts_with(base.join("mobi_media")));
    assert!(resolved.exists());
    let _ = fs::remove_dir_all(&base);
}
