// the parts of php's libxml glue that need the C preprocessor or C varargs:
// libxml's printf-style error callbacks format their message here and hand
// it to libxml.zig, and the deprecated parser globals (macros over
// per-thread accessors that change between libxml2 releases) are saved,
// sanitized and restored as php's PHP_LIBXML_SANITIZE_GLOBALS does

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <libxml/parser.h>
#include <libxml/xmlerror.h>
#include <libxml/globals.h>

// libxml.zig: error_type is php's php_libxml_error_level
extern void zphp_libxml_report(int error_type, void *ctx, const char *msg, size_t len);

static void report_va(int error_type, void *ctx, const char *msg, va_list ap)
{
	char small[1024];
	va_list copy;
	va_copy(copy, ap);
	int len = vsnprintf(small, sizeof(small), msg, copy);
	va_end(copy);
	if (len < 0) {
		return;
	}
	if ((size_t) len < sizeof(small)) {
		zphp_libxml_report(error_type, ctx, small, (size_t) len);
		return;
	}
	char *big = malloc((size_t) len + 1);
	if (big == NULL) {
		return;
	}
	vsnprintf(big, (size_t) len + 1, msg, ap);
	zphp_libxml_report(error_type, ctx, big, (size_t) len);
	free(big);
}

// php_libxml_error_handler
void zphp_libxml_error_handler(void *ctx, const char *msg, ...)
{
	va_list ap;
	va_start(ap, msg);
	report_va(0, ctx, msg, ap);
	va_end(ap);
}

// php_libxml_ctx_error
void zphp_libxml_ctx_error(void *ctx, const char *msg, ...)
{
	va_list ap;
	va_start(ap, msg);
	report_va(1, ctx, msg, ap);
	va_end(ap);
}

// php_libxml_ctx_warning
void zphp_libxml_ctx_warning(void *ctx, const char *msg, ...)
{
	va_list ap;
	va_start(ap, msg);
	report_va(2, ctx, msg, ap);
	va_end(ap);
}

#if defined(__GNUC__)
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
#endif

// PHP_LIBXML_SANITIZE_GLOBALS: saved[] receives the old values
void zphp_libxml_sanitize_globals(int saved[6])
{
	saved[0] = xmlLoadExtDtdDefaultValue;
	xmlLoadExtDtdDefaultValue = 0;
	saved[1] = xmlDoValidityCheckingDefaultValue;
	xmlDoValidityCheckingDefaultValue = 0;
	saved[2] = xmlPedanticParserDefault(0);
	saved[3] = xmlSubstituteEntitiesDefault(0);
	saved[4] = xmlLineNumbersDefault(0);
	saved[5] = xmlKeepBlanksDefault(1);
}

// PHP_LIBXML_RESTORE_GLOBALS
void zphp_libxml_restore_globals(const int saved[6])
{
	xmlLoadExtDtdDefaultValue = saved[0];
	xmlDoValidityCheckingDefaultValue = saved[1];
	(void) xmlPedanticParserDefault(saved[2]);
	(void) xmlSubstituteEntitiesDefault(saved[3]);
	(void) xmlLineNumbersDefault(saved[4]);
	(void) xmlKeepBlanksDefault(saved[5]);
}

// xmlKeepBlanksDefault and xmlSubstituteEntitiesDefault alone, which
// dom_document_parser sets around its parse
int zphp_libxml_keep_blanks_default(int value)
{
	return xmlKeepBlanksDefault(value);
}

int zphp_libxml_substitute_entities_default(int value)
{
	return xmlSubstituteEntitiesDefault(value);
}

// xmlSaveNoEmptyTags, set around a save: the old value
int zphp_libxml_save_no_empty_tags(int value)
{
	int old = xmlSaveNoEmptyTags;
	xmlSaveNoEmptyTags = value;
	return old;
}

int zphp_libxml_get_save_no_empty_tags(void)
{
	return xmlSaveNoEmptyTags;
}

// xmlParserVersion is a macro over a per-thread accessor in some libxml2
// builds (macOS's), so its value is read here
const char *zphp_libxml_parser_version(void)
{
	return xmlParserVersion;
}
