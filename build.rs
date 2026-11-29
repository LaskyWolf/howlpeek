use cxx_qt_build::{CxxQtBuilder, QmlModule};

fn main() {
    CxxQtBuilder::new_qml_module(QmlModule::new("com.howlpeek").qml_files(["qml/Main.qml", "qml/ImageView.qml", "qml/FontView.qml", "qml/MediaView.qml", "qml/SheetView.qml", "qml/TextView.qml", "qml/PdfView.qml", "qml/FolderView.qml", "qml/ArchiveView.qml", "qml/OfficeView.qml", "qml/SlideView.qml", "qml/ModelView.qml", "qml/FileDetails.qml", "qml/FileMenu.qml", "qml/PdfEditor.qml", "qml/PdfReader.qml", "qml/Book.qml", "qml/Strip.qml", "qml/ComicView.qml", "qml/ImageEditor.qml", "qml/Lucide.qml", "qml/Tool.qml", "qml/ActionButton.qml", "qml/Card.qml", "qml/Swatch.qml", "qml/MiddlePan.qml"]))
        .qt_module("Widgets")
        .qt_module("DBus")
        .qt_module("Network")
        .qt_module("QuickControls2")
        .qt_module("Quick")
        .qt_module("Pdf")
        .files(["rust/app.rs", "rust/helpers.rs", "rust/media.rs", "rust/sheet.rs", "rust/text.rs", "rust/browse.rs", "rust/office.rs", "rust/model.rs", "rust/details.rs", "rust/desktop.rs", "rust/pdfedit.rs", "rust/tools.rs", "rust/ai.rs", "rust/comic.rs", "rust/edit.rs"])
        .cpp_file("cpp/helpers.cpp")
        .build();
    // List these Qt libraries again after the C++ helpers that use them: with --as-needed (Fedora's
    // default), the linker drops a library listed before the code that needs it
    for module in ["Widgets", "DBus", "Network", "Pdf", "QuickControls2", "Quick", "Qml", "Gui", "Core"] {
        println!("cargo:rustc-link-lib=Qt6{module}");
    }
}
