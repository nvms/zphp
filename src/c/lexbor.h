// the vendored lexbor's api the modern dom uses: the html5 parser, the
// encodings and the css selector parser
#define LEXBOR_STATIC
#include <lexbor/html/parser.h>
#include <lexbor/html/encoding.h>
#include <lexbor/html/interfaces/document.h>
#include <lexbor/html/interfaces/element.h>
#include <lexbor/html/interfaces/template_element.h>
#include <lexbor/dom/dom.h>
#include <lexbor/dom/interfaces/element.h>
#include <lexbor/tag/tag.h>
#include <lexbor/ns/ns.h>
#include <lexbor/encoding/encoding.h>
#include <lexbor/core/swar.h>
#include <lexbor/core/array_obj.h>
#include <lexbor/css/parser.h>
#include <lexbor/css/selectors/selectors.h>
#include <lexbor/css/css.h>
