; extends

(module_declaration
  "module" @keyword.import)

(module_declaration
  "export" @keyword.import)

(import_declaration
  "import" @keyword.import)

(export_declaration
  "export" @keyword.import)

(module_name
  (identifier) @module)
