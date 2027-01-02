#+vet !unused-procedures
package dom

import "lib:web/html"
import "lib:web/js"

// The classes that a script sees, and which one an element has. https://html.spec.whatwg.org/multipage/indices.html#element-interfaces

@(private)
Interface :: enum u8 {
	None,
	Event_Target, Node, Attr, Character_Data, Text, Comment, Instruction, Doctype, Fragment, Shadow_Root, Document,
	Element, Svg_Element, Math_Element, Html_Element,
	Anchor, Area, Audio, Base, Body, Br, Button, Canvas, Data, Datalist, Details, Dialog, Directory, Div, Dlist, Embed, Fieldset, Font, Form, Frame,
	Frameset, Heading, Head, Hr, Html, Iframe, Image, Input, Label, Legend, Li, Link, Map, Marquee, Media, Menu, Meta, Meter, Mod, Object, Ol,
	Optgroup, Option, Output, Paragraph, Param, Picture, Pre, Progress, Quote, Script, Select, Slot, Source, Span, Style, Table, Caption, Cell, Col,
	Row, Section, Template, Textarea, Time, Title, Track, Ul, Unknown, Video,
	Node_List, Html_Collection, Options_Collection, Dom_Token_List, Dom_String_Map, Named_Node_Map, Dom_Exception, Dom_Implementation, Dom_Parser, Tree_Walker, Node_Filter,
	Custom_Elements, Style_Declaration, Style_Sheet, Css_Sheet, Css_Rule, Css_Style_Rule, Css_Group_Rule, Css_Media_Rule, Css_Supports_Rule, Css_Container_Rule, Css_Layer_Rule,
	Css_Keyframes_Rule, Css_Keyframe_Rule, Css_Font_Rule, Css_Import_Rule, Css, Image_Maker, Message_Channel, Message_Port, Web_Socket, Dom_Rect, Sight_Observer, Seen_Entry, Resize_Observer, Resized_Entry, Abort_Controller, Abort_Signal, Media_Query_List, Window, Location, History, Navigator, Performance, Storage, Mutation_Observer, Mutation_Record,
	Headers, Request, Response, Form_Data, Blob, File, Xhr_Target, Xhr, Xhr_Upload,
	Event, Custom_Event, Ui_Event, Mouse_Event, Wheel_Event, Pointer_Event, Keyboard_Event, Focus_Event, Input_Event, Composition_Event, Error_Event,
	Rejection_Event, Message_Event, Hash_Event, Pop_Event, Progress_Event, Submit_Event,
	Close_Event, Page_Event, Version_Event, Storage_Event, Animation_Event, Transition_Event, Playback_Event, Toggle_Event, Command_Event, Form_Data_Event, Clipboard_Event, Track_Event, Drag_Event,
	Element_Internals, Validity_State, Custom_State_Set, Media_Error, Text_Track, Text_Track_List, Text_Track_Cue, Vtt_Cue, Cue_List,
	Abstract_Range, Range, Static_Range, Selection, Node_Iterator, Cdata, Xml_Document,
	Audio_Maker, Option_Maker, File_Reader, Path, Context_2D, Canvas_Gradient, Canvas_Pattern, Image_Data, Text_Metrics, Worker, Worker_Scope,
	Performance_Entry, Performance_Mark, Performance_Measure, Performance_Navigation, Performance_Observer, Performance_List,
	Animation, Css_Transition, Animation_Effect, Keyframe_Effect, Animation_Timeline, Document_Timeline,
	Readable_Stream, Readable_Reader, Readable_Controller, Readable_Iterator, Count_Strategy, Byte_Strategy,
	Writable_Stream, Writable_Writer, Writable_Controller, Transform_Stream, Transform_Controller, Text_Decoder_Stream, Text_Encoder_Stream,
	Text_List, Base_Factory, Base_Request, Base_Open_Request, Base_Link, Base_Transaction, Base_Store, Base_Index, Base_Cursor, Base_Cursor_Value, Base_Range,
	Subtle_Crypto, Crypto_Key,
	Offscreen_Canvas, Offscreen_Context, Video_Frame, Video_Space,
	Font_Face_Set,
}

@(private)
Kind :: struct {
	name:   string,
	parent: Interface,
}

@(private, rodata)
KINDS := [Interface]Kind {
	.None = {}, .Event_Target = {"EventTarget", .None}, .Node = {"Node", .Event_Target}, .Attr = {"Attr", .Node},
	.Character_Data = {"CharacterData", .Node}, .Text = {"Text", .Character_Data}, .Comment = {"Comment", .Character_Data},
	.Instruction = {"ProcessingInstruction", .Character_Data}, .Doctype = {"DocumentType", .Node}, .Fragment = {"DocumentFragment", .Node}, .Shadow_Root = {"ShadowRoot", .Fragment},
	.Document = {"Document", .Node}, .Element = {"Element", .Node}, .Svg_Element = {"SVGElement", .Element}, .Math_Element = {"MathMLElement", .Element},
	.Html_Element = {"HTMLElement", .Element},
	.Anchor = {"HTMLAnchorElement", .Html_Element}, .Area = {"HTMLAreaElement", .Html_Element}, .Audio = {"HTMLAudioElement", .Media},
	.Base = {"HTMLBaseElement", .Html_Element}, .Body = {"HTMLBodyElement", .Html_Element}, .Br = {"HTMLBRElement", .Html_Element},
	.Button = {"HTMLButtonElement", .Html_Element}, .Canvas = {"HTMLCanvasElement", .Html_Element}, .Data = {"HTMLDataElement", .Html_Element},
	.Datalist = {"HTMLDataListElement", .Html_Element}, .Details = {"HTMLDetailsElement", .Html_Element}, .Dialog = {"HTMLDialogElement", .Html_Element},
	.Directory = {"HTMLDirectoryElement", .Html_Element}, .Div = {"HTMLDivElement", .Html_Element}, .Dlist = {"HTMLDListElement", .Html_Element},
	.Embed = {"HTMLEmbedElement", .Html_Element}, .Fieldset = {"HTMLFieldSetElement", .Html_Element}, .Font = {"HTMLFontElement", .Html_Element},
	.Form = {"HTMLFormElement", .Html_Element}, .Frame = {"HTMLFrameElement", .Html_Element}, .Frameset = {"HTMLFrameSetElement", .Html_Element},
	.Heading = {"HTMLHeadingElement", .Html_Element}, .Head = {"HTMLHeadElement", .Html_Element}, .Hr = {"HTMLHRElement", .Html_Element},
	.Html = {"HTMLHtmlElement", .Html_Element}, .Iframe = {"HTMLIFrameElement", .Html_Element}, .Image = {"HTMLImageElement", .Html_Element},
	.Input = {"HTMLInputElement", .Html_Element}, .Label = {"HTMLLabelElement", .Html_Element}, .Legend = {"HTMLLegendElement", .Html_Element},
	.Li = {"HTMLLIElement", .Html_Element}, .Link = {"HTMLLinkElement", .Html_Element}, .Map = {"HTMLMapElement", .Html_Element},
	.Marquee = {"HTMLMarqueeElement", .Html_Element}, .Media = {"HTMLMediaElement", .Html_Element}, .Menu = {"HTMLMenuElement", .Html_Element},
	.Meta = {"HTMLMetaElement", .Html_Element}, .Meter = {"HTMLMeterElement", .Html_Element}, .Mod = {"HTMLModElement", .Html_Element},
	.Object = {"HTMLObjectElement", .Html_Element}, .Ol = {"HTMLOListElement", .Html_Element}, .Optgroup = {"HTMLOptGroupElement", .Html_Element},
	.Option = {"HTMLOptionElement", .Html_Element}, .Output = {"HTMLOutputElement", .Html_Element}, .Paragraph = {"HTMLParagraphElement", .Html_Element},
	.Param = {"HTMLParamElement", .Html_Element}, .Picture = {"HTMLPictureElement", .Html_Element}, .Pre = {"HTMLPreElement", .Html_Element},
	.Progress = {"HTMLProgressElement", .Html_Element}, .Quote = {"HTMLQuoteElement", .Html_Element}, .Script = {"HTMLScriptElement", .Html_Element},
	.Select = {"HTMLSelectElement", .Html_Element}, .Slot = {"HTMLSlotElement", .Html_Element}, .Source = {"HTMLSourceElement", .Html_Element},
	.Span = {"HTMLSpanElement", .Html_Element}, .Style = {"HTMLStyleElement", .Html_Element}, .Table = {"HTMLTableElement", .Html_Element},
	.Caption = {"HTMLTableCaptionElement", .Html_Element}, .Cell = {"HTMLTableCellElement", .Html_Element}, .Col = {"HTMLTableColElement", .Html_Element},
	.Row = {"HTMLTableRowElement", .Html_Element}, .Section = {"HTMLTableSectionElement", .Html_Element}, .Template = {"HTMLTemplateElement", .Html_Element},
	.Textarea = {"HTMLTextAreaElement", .Html_Element}, .Time = {"HTMLTimeElement", .Html_Element}, .Title = {"HTMLTitleElement", .Html_Element},
	.Track = {"HTMLTrackElement", .Html_Element}, .Ul = {"HTMLUListElement", .Html_Element}, .Unknown = {"HTMLUnknownElement", .Html_Element},
	.Video = {"HTMLVideoElement", .Media},
	.Node_List = {"NodeList", .None}, .Html_Collection = {"HTMLCollection", .None}, .Options_Collection = {"HTMLOptionsCollection", .Html_Collection}, .Dom_Token_List = {"DOMTokenList", .None},
	.Dom_String_Map = {"DOMStringMap", .None}, .Named_Node_Map = {"NamedNodeMap", .None}, .Dom_Exception = {"DOMException", .None},
	.Dom_Implementation = {"DOMImplementation", .None}, .Dom_Parser = {"DOMParser", .None}, .Tree_Walker = {"TreeWalker", .None}, .Node_Filter = {"NodeFilter", .None},
	.Style_Sheet = {"StyleSheet", .None}, .Css_Sheet = {"CSSStyleSheet", .Style_Sheet}, .Css_Rule = {"CSSRule", .None}, .Css_Style_Rule = {"CSSStyleRule", .Css_Rule},
	.Css_Group_Rule = {"CSSGroupingRule", .Css_Rule}, .Css_Media_Rule = {"CSSMediaRule", .Css_Group_Rule}, .Css_Supports_Rule = {"CSSSupportsRule", .Css_Group_Rule},
	.Css_Container_Rule = {"CSSContainerRule", .Css_Group_Rule}, .Css_Layer_Rule = {"CSSLayerBlockRule", .Css_Group_Rule},
	.Css_Keyframes_Rule = {"CSSKeyframesRule", .Css_Rule}, .Css_Keyframe_Rule = {"CSSKeyframeRule", .Css_Rule}, .Css_Font_Rule = {"CSSFontFaceRule", .Css_Rule},
	.Css_Import_Rule = {"CSSImportRule", .Css_Rule},
	.Style_Declaration = {"CSSStyleDeclaration", .None}, .Css = {"CSS", .None}, .Image_Maker = {"Image", .Image},
	.Message_Channel = {"MessageChannel", .None}, .Message_Port = {"MessagePort", .Event_Target}, .Web_Socket = {"WebSocket", .Event_Target},
	.Dom_Rect = {"DOMRect", .None}, .Sight_Observer = {"IntersectionObserver", .None}, .Seen_Entry = {"IntersectionObserverEntry", .None},
	.Resize_Observer = {"ResizeObserver", .None}, .Resized_Entry = {"ResizeObserverEntry", .None},
	.Abort_Controller = {"AbortController", .None}, .Abort_Signal = {"AbortSignal", .Event_Target}, .Media_Query_List = {"MediaQueryList", .Event_Target},
	.Custom_Elements = {"CustomElementRegistry", .None}, .Window = {"Window", .Event_Target}, .Location = {"Location", .None}, .History = {"History", .None}, .Navigator = {"Navigator", .None}, .Performance = {"Performance", .None},
	.Storage = {"Storage", .None}, .Mutation_Observer = {"MutationObserver", .None}, .Mutation_Record = {"MutationRecord", .None},
	.Headers = {"Headers", .None}, .Request = {"Request", .None}, .Response = {"Response", .None}, .Form_Data = {"FormData", .None},
	.Blob = {"Blob", .None}, .File = {"File", .Blob}, .Subtle_Crypto = {"SubtleCrypto", .None}, .Crypto_Key = {"CryptoKey", .None},
	.Offscreen_Canvas = {"OffscreenCanvas", .Event_Target}, .Offscreen_Context = {"OffscreenCanvasRenderingContext2D", .None},
	.Font_Face_Set = {"FontFaceSet", .Event_Target},
	.Video_Frame = {"VideoFrame", .None}, .Video_Space = {"VideoColorSpace", .None},
	.Xhr_Target = {"XMLHttpRequestEventTarget", .Event_Target}, .Xhr = {"XMLHttpRequest", .Xhr_Target}, .Xhr_Upload = {"XMLHttpRequestUpload", .Xhr_Target},
	.Event = {"Event", .None}, .Custom_Event = {"CustomEvent", .Event}, .Ui_Event = {"UIEvent", .Event}, .Mouse_Event = {"MouseEvent", .Ui_Event},
	.Wheel_Event = {"WheelEvent", .Mouse_Event}, .Pointer_Event = {"PointerEvent", .Mouse_Event}, .Keyboard_Event = {"KeyboardEvent", .Ui_Event},
	.Focus_Event = {"FocusEvent", .Ui_Event}, .Input_Event = {"InputEvent", .Ui_Event}, .Composition_Event = {"CompositionEvent", .Ui_Event},
	.Error_Event = {"ErrorEvent", .Event}, .Rejection_Event = {"PromiseRejectionEvent", .Event}, .Message_Event = {"MessageEvent", .Event},
	.Hash_Event = {"HashChangeEvent", .Event}, .Pop_Event = {"PopStateEvent", .Event}, .Progress_Event = {"ProgressEvent", .Event}, .Submit_Event = {"SubmitEvent", .Event},
	.Abstract_Range = {"AbstractRange", .None}, .Range = {"Range", .Abstract_Range}, .Static_Range = {"StaticRange", .Abstract_Range},
	.Selection = {"Selection", .None}, .Node_Iterator = {"NodeIterator", .None}, .Cdata = {"CDATASection", .Text}, .Xml_Document = {"XMLDocument", .Document},
	.Close_Event = {"CloseEvent", .Event}, .Page_Event = {"PageTransitionEvent", .Event}, .Storage_Event = {"StorageEvent", .Event},
	.Animation_Event = {"AnimationEvent", .Event}, .Transition_Event = {"TransitionEvent", .Event}, .Toggle_Event = {"ToggleEvent", .Event},
	.Command_Event = {"CommandEvent", .Event},
	.Form_Data_Event = {"FormDataEvent", .Event}, .Clipboard_Event = {"ClipboardEvent", .Event}, .Drag_Event = {"DragEvent", .Mouse_Event},
	.Audio_Maker = {"Audio", .Audio}, .Option_Maker = {"Option", .Option}, .File_Reader = {"FileReader", .Event_Target}, .Path = {"Path2D", .None},
	.Context_2D = {"CanvasRenderingContext2D", .None}, .Canvas_Gradient = {"CanvasGradient", .None}, .Canvas_Pattern = {"CanvasPattern", .None},
	.Image_Data = {"ImageData", .None}, .Text_Metrics = {"TextMetrics", .None}, .Worker = {"Worker", .Event_Target}, .Worker_Scope = {"DedicatedWorkerGlobalScope", .Event_Target},
	.Performance_Entry = {"PerformanceEntry", .None}, .Performance_Mark = {"PerformanceMark", .Performance_Entry}, .Performance_Measure = {"PerformanceMeasure", .Performance_Entry},
	.Performance_Navigation = {"PerformanceNavigationTiming", .Performance_Entry}, .Performance_Observer = {"PerformanceObserver", .None},
	.Performance_List = {"PerformanceObserverEntryList", .None},
	.Element_Internals = {"ElementInternals", .None}, .Validity_State = {"ValidityState", .None}, .Custom_State_Set = {"CustomStateSet", .None},
	.Media_Error = {"MediaError", .None}, .Text_Track = {"TextTrack", .Event_Target}, .Text_Track_List = {"TextTrackList", .Event_Target},
	.Text_Track_Cue = {"TextTrackCue", .Event_Target}, .Vtt_Cue = {"VTTCue", .Text_Track_Cue}, .Cue_List = {"TextTrackCueList", .None}, .Track_Event = {"TrackEvent", .Event},
	.Animation = {"Animation", .Event_Target}, .Css_Transition = {"CSSTransition", .Animation}, .Animation_Effect = {"AnimationEffect", .None}, .Keyframe_Effect = {"KeyframeEffect", .Animation_Effect},
	.Animation_Timeline = {"AnimationTimeline", .None}, .Document_Timeline = {"DocumentTimeline", .Animation_Timeline}, .Playback_Event = {"AnimationPlaybackEvent", .Event},
	.Readable_Stream = {"ReadableStream", .None}, .Readable_Reader = {"ReadableStreamDefaultReader", .None}, .Readable_Controller = {"ReadableStreamDefaultController", .None},
	.Readable_Iterator = {"ReadableStream AsyncIterator", .None}, .Count_Strategy = {"CountQueuingStrategy", .None}, .Byte_Strategy = {"ByteLengthQueuingStrategy", .None},
	.Writable_Stream = {"WritableStream", .None}, .Writable_Writer = {"WritableStreamDefaultWriter", .None}, .Writable_Controller = {"WritableStreamDefaultController", .None},
	.Transform_Stream = {"TransformStream", .None}, .Transform_Controller = {"TransformStreamDefaultController", .None},
	.Text_Decoder_Stream = {"TextDecoderStream", .None}, .Text_Encoder_Stream = {"TextEncoderStream", .None},
	.Text_List = {"DOMStringList", .None}, .Base_Factory = {"IDBFactory", .None}, .Base_Request = {"IDBRequest", .Event_Target},
	.Base_Open_Request = {"IDBOpenDBRequest", .Base_Request}, .Base_Link = {"IDBDatabase", .Event_Target}, .Base_Transaction = {"IDBTransaction", .Event_Target},
	.Base_Store = {"IDBObjectStore", .None}, .Base_Index = {"IDBIndex", .None}, .Base_Cursor = {"IDBCursor", .None},
	.Base_Cursor_Value = {"IDBCursorWithValue", .Base_Cursor}, .Base_Range = {"IDBKeyRange", .None}, .Version_Event = {"IDBVersionChangeEvent", .Event},
}

// What stands for a node
@(private)
interface_of :: proc "contextless" (doc: ^html.Document, id: Id) -> Interface {
	n := &doc.nodes[id]
	switch n.kind {
	case .Document:
		_, is_xml := html.attr(doc, id, "xml") // see `document_of`
		return .Xml_Document if is_xml else .Document
	case .Text:        return .Cdata if .Cdata in n.marks else .Text
	case .Comment:     return .Comment
	case .Doctype:     return .Doctype
	case .Instruction: return .Instruction
	case .Fragment:    return .Shadow_Root if html.host_of(doc, id) != 0 else .Fragment
	case .Free:        return .Node
	case .Element:
	}
	switch n.space {
	case .Svg:  return .Svg_Element
	case .Math: return .Math_Element
	case .Other: return .Element
	case .None:
	}
	#partial switch n.tag {
	case .A: return .Anchor
	case .Area: return .Area
	case .Audio: return .Audio
	case .Base: return .Base
	case .Body: return .Body
	case .Br: return .Br
	case .Button: return .Button
	case .Canvas: return .Canvas
	case .Data: return .Data
	case .Datalist: return .Datalist
	case .Details: return .Details
	case .Dialog: return .Dialog
	case .Dir: return .Directory
	case .Div: return .Div
	case .Dl: return .Dlist
	case .Embed: return .Embed
	case .Fieldset: return .Fieldset
	case .Font: return .Font
	case .Form: return .Form
	case .Frame: return .Frame
	case .Frameset: return .Frameset
	case .H1, .H2, .H3, .H4, .H5, .H6: return .Heading
	case .Head: return .Head
	case .Hr: return .Hr
	case .Html: return .Html
	case .Iframe: return .Iframe
	case .Img: return .Image
	case .Input: return .Input
	case .Label: return .Label
	case .Legend: return .Legend
	case .Li: return .Li
	case .Link: return .Link
	case .Map: return .Map
	case .Marquee: return .Marquee
	case .Menu: return .Menu
	case .Meta: return .Meta
	case .Meter: return .Meter
	case .Ins, .Del: return .Mod
	case .Object: return .Object
	case .Ol: return .Ol
	case .Optgroup: return .Optgroup
	case .Option: return .Option
	case .Output: return .Output
	case .P: return .Paragraph
	case .Param: return .Param
	case .Picture: return .Picture
	case .Pre, .Listing, .Xmp: return .Pre
	case .Progress: return .Progress
	case .Q, .Blockquote: return .Quote
	case .Script: return .Script
	case .Select: return .Select
	case .Slot: return .Slot
	case .Source: return .Source
	case .Span: return .Span
	case .Style: return .Style
	case .Table: return .Table
	case .Caption: return .Caption
	case .Td, .Th: return .Cell
	case .Col, .Colgroup: return .Col
	case .Tr: return .Row
	case .Tbody, .Thead, .Tfoot: return .Section
	case .Template: return .Template
	case .Textarea: return .Textarea
	case .Time: return .Time
	case .Title: return .Title
	case .Track: return .Track
	case .Ul: return .Ul
	case .Video: return .Video
	case .Applet, .Bgsound, .Image, .Keygen, .Mglyph, .Mi, .Mn, .Mo, .Ms, .Mtext, .Annotation_Xml, .Desc, .Foreignobject, .Math, .Svg: return .Unknown
	case .Unknown:
		for c in transmute([]u8)html.name_of(doc, id) {
			if c == '-' { // https://html.spec.whatwg.org/multipage/dom.html#htmlunknownelement
				return .Html_Element
			}
		}
		return .Unknown
	}
	return .Html_Element
}

// -- The tables for lib:web/js, which has to have them for as long as the program runs --

@(private)
classes: [Interface]js.Class
@(private)
rows: [2048]js.Accessor_Row // of all classes
@(private)
row_count: int
@(private)
field_slots: [len(FIELDS)]u8

@(private)
interface_from :: proc "contextless" (class: rawptr) -> Interface {
	return Interface((uintptr(class) - uintptr(&classes)) / size_of(js.Class))
}

@(private)
row_add :: proc "contextless" (row: js.Accessor_Row) {
	rows[row_count] = row
	row_count += 1
}

@(private)
handlers_add :: proc "contextless" (names: ..string) {
	for name in names {
		for one, i in HANDLERS {
			if one == name {
				row_add({name, handler_read, handler_write, i32(i)})
			}
		}
	}
}

@(private)
rows_fill :: proc "contextless" (which: Interface, own: []js.Accessor_Row) {
	from := row_count
	for row in own {
		row_add(row)
	}
	for r, i in REFLECTS {
		if r.on == which {
			row_add({r.name, reflect_get, reflect_set, i32(i)})
		}
	}
	for f, i in FIELDS {
		if f.of == which {
			field_slots[i] = u8(field_slot(i))
			row_add({f.name, event_field, nil, i32(i)})
		}
	}
	#partial switch which {
	case .Html_Element, .Svg_Element, .Document, .Window:
		for name, i in HANDLERS[:HANDLERS_USUAL + (HANDLERS_OF_WINDOW if which == .Window else 0)] {
			row_add({name, handler_read, handler_write, i32(i)})
		}
	case .Body, .Frameset: // https://html.spec.whatwg.org/multipage/webappapis.html#windoweventhandlers
		for name, i in HANDLERS[HANDLERS_USUAL:][:HANDLERS_OF_WINDOW] {
			row_add({name, handler_read, handler_write, i32(HANDLERS_USUAL + i)})
		}
	case .Abort_Signal: handlers_add("onabort")
	case .Message_Port: row_add({"onmessage", handler_read, port_handler_write, i32(HANDLERS_USUAL + ONMESSAGE)})
	case .Text_Track:      handlers_add("oncuechange")
	case .Text_Track_List: handlers_add("onaddtrack", "onchange", "onremovetrack")
	case .Text_Track_Cue:  handlers_add("onenter", "onexit")
	case .Worker:       handlers_add("onmessage", "onmessageerror", "onerror")
	case .Worker_Scope: handlers_add("onmessage", "onmessageerror", "onerror", "onrejectionhandled", "onunhandledrejection")
	case .Web_Socket:   handlers_add("onopen", "onmessage", "onerror", "onclose")
	case .Animation:    handlers_add("oncancel", "onfinish", "onremove")
	case .Base_Request:      handlers_add("onsuccess", "onerror")
	case .Base_Open_Request: handlers_add("onblocked", "onupgradeneeded")
	case .Base_Link:         handlers_add("onabort", "onclose", "onerror", "onversionchange")
	case .Base_Transaction:  handlers_add("onabort", "oncomplete", "onerror")
	case .File_Reader:  handlers_add("onabort", "onerror", "onload", "onloadend", "onloadstart", "onprogress")
	case .Xhr_Target:   handlers_add("onabort", "onerror", "onload", "onloadend", "onloadstart", "onprogress", "ontimeout")
	case .Xhr:          handlers_add("onreadystatechange")
	case .Input, .Textarea, .Select, .Button, .Fieldset, .Output, .Object:
		for row in CHECK_ROWS {
			row_add(row)
		}
	}
	classes[which].accessors = rows[from:row_count]
}

@(private)
classes_fill :: proc "contextless" () {
	if classes[.Node].name != "" {
		return
	}
	for kind, which in KINDS {
		classes[which].name = kind.name
		classes[which].parent = &classes[kind.parent] if kind.parent != .None else nil
		classes[which].above = .Object
	}
	of :: proc "contextless" (which: Interface, methods: []js.Method, own: []js.Accessor_Row) {
		classes[which].methods = methods
		rows_fill(which, own)
	}
	maker :: proc "contextless" (which: Interface, make: js.Native_Proc, arity := u8(0)) {
		classes[which].make, classes[which].arity = make, arity
	}
	row_count = 0
	of(.Event_Target, TARGET_METHODS[:], {})
	of(.Node, NODE_METHODS[:], NODE_ROWS[:])
	of(.Attr, {}, ATTR_ROWS[:])
	of(.Character_Data, DATA_METHODS[:], DATA_ROWS[:])
	of(.Text, TEXT_METHODS[:], TEXT_ROWS[:])
	of(.Instruction, INSTRUCTION_METHODS[:], INSTRUCTION_ROWS[:])
	of(.Doctype, CHILD_METHODS[:], DOCTYPE_ROWS[:])
	of(.Fragment, PARENT_METHODS[:], PARENT_ROWS[:])
	of(.Shadow_Root, SHADOW_METHODS[:], SHADOW_ROWS[:])
	of(.Document, DOCUMENT_METHODS[:], DOCUMENT_ROWS[:])
	of(.Element, ELEMENT_METHODS[:], ELEMENT_ROWS[:])
	of(.Html_Element, HTML_METHODS[:], HTML_ROWS[:])
	of(.Svg_Element, {}, SVG_ROWS[:])
	of(.Math_Element, {}, SVG_ROWS[:])
	for which in Interface.Anchor ..= Interface.Video {
		#partial switch which {
		case .Anchor, .Area: of(which, LINK_METHODS[:], LINK_ROWS[:])
		case .Link:     of(which, {}, LINKED_ROWS[:])
		case .Style:    of(which, {}, LINKED_ROWS[:1])
		case .Script:   of(which, {}, SCRIPT_ROWS[:])
		case .Image:    of(which, {}, IMAGE_ROWS[:])
		case .Form:     of(which, FORM_METHODS[:], FORM_ROWS[:])
		case .Input:    of(which, CARET_METHODS[:], INPUT_ROWS[:])
		case .Textarea: of(which, CARET_METHODS[:], AREA_ROWS[:])
		case .Label:    of(which, {}, LABEL_ROWS[:])
		case .Button:   of(which, CHECK_METHODS[:], BUTTON_ROWS[:])
		case .Fieldset: of(which, CHECK_METHODS[:], FIELDSET_ROWS[:])
		case .Object:   of(which, OBJECT_METHODS[:], OBJECT_ROWS[:])
		case .Select:   of(which, SELECT_METHODS[:], SELECT_ROWS[:])
		case .Datalist: of(which, {}, DATALIST_ROWS[:])
		case .Table:    of(which, {}, TABLE_ROWS[:])
		case .Section:  of(which, {}, SECTION_ROWS[:])
		case .Row:      of(which, {}, ROW_ROWS[:])
		case .Slot:     of(which, SLOT_METHODS[:], {})
		case .Template: of(which, {}, TEMPLATE_ROWS[:])
		case .Option:   of(which, {}, OPTION_ROWS[:])
		case .Meter:    of(which, {}, METER_ROWS[:])
		case .Progress: of(which, {}, PROGRESS_ROWS[:])
		case .Media:    of(which, PLAYER_METHODS[:], PLAYER_ROWS[:])
		case .Video:    of(which, {}, VIDEO_ROWS[:])
		case .Track:    of(which, {}, TRACK_ELEMENT_ROWS[:])
		case .Canvas:   of(which, CANVAS_METHODS[:], {})
		case .Iframe:   of(which, DRAWING_METHODS[:], FRAME_ROWS[:])
		case .Frame:    of(which, {}, FRAME_ROWS[:])
		case .Embed:    of(which, DRAWING_METHODS[:], {})
		case .Output:   of(which, CHECK_METHODS[:], OUTPUT_ROWS[:])
		case: of(which, {}, {})
		}
	}
	of(.Node_List, LIST_METHODS[:1], LIST_ROWS[:])
	of(.Html_Collection, LIST_METHODS[:], LIST_ROWS[:])
	of(.Options_Collection, OPTIONS_METHODS[:], OPTIONS_ROWS[:])
	of(.Dom_Token_List, TOKENS_METHODS[:], TOKENS_ROWS[:])
	of(.Style_Declaration, STYLE_METHODS[:], STYLE_ROWS[:])
	of(.Css, CSS_METHODS[:], {})
	of(.Style_Sheet, {}, SHEET_ROWS[:])
	of(.Css_Sheet, CSS_SHEET_METHODS[:], CSS_SHEET_ROWS[:])
	of(.Css_Rule, {}, RULE_ROWS[:])
	of(.Css_Style_Rule, {}, STYLE_RULE_ROWS[:])
	of(.Css_Group_Rule, GROUP_RULE_METHODS[:], GROUP_RULE_ROWS[:])
	of(.Css_Media_Rule, {}, MEDIA_RULE_ROWS[:])
	of(.Css_Supports_Rule, {}, MEDIA_RULE_ROWS[:1])
	of(.Css_Container_Rule, {}, MEDIA_RULE_ROWS[:1])
	of(.Css_Keyframes_Rule, KEYFRAMES_RULE_METHODS[:], KEYFRAMES_RULE_ROWS[:])
	of(.Css_Keyframe_Rule, {}, KEYFRAME_RULE_ROWS[:])
	of(.Css_Font_Rule, {}, STYLE_RULE_ROWS[:1])
	of(.Font_Face_Set, FONTS_METHODS[:], FONTS_ROWS[:])
	of(.Custom_Elements, CUSTOM_METHODS[:], {})
	of(.Element_Internals, INTERNALS_METHODS[:], INTERNALS_ROWS[:])
	of(.Validity_State, {}, VALIDITY_ROWS[:])
	of(.Custom_State_Set, STATES_METHODS[:], STATES_ROWS[:])
	of(.Media_Error, {}, MEDIA_ERROR_ROWS[:])
	of(.Text_Track, TRACK_METHODS[:], TRACK_ROWS[:])
	of(.Text_Track_List, TRACK_LIST_METHODS[:], TRACK_LIST_ROWS[:])
	of(.Text_Track_Cue, {}, CUE_ROWS[:])
	of(.Vtt_Cue, VTT_METHODS[:], VTT_ROWS[:])
	of(.Cue_List, CUE_LIST_METHODS[:], CUE_LIST_ROWS[:])
	classes[.Text_Track_List].lists, classes[.Cue_List].lists = .Items, .Items
	of(.Readable_Stream, READABLE_METHODS[:], READABLE_ROWS[:])
	of(.Readable_Reader, READER_METHODS[:], READER_ROWS[:])
	of(.Readable_Controller, SOURCE_METHODS[:], SOURCE_ROWS[:])
	of(.Readable_Iterator, READABLE_ITERATOR_METHODS[:], {})
	of(.Count_Strategy, {}, COUNT_STRATEGY_ROWS[:])
	of(.Byte_Strategy, {}, BYTE_STRATEGY_ROWS[:])
	of(.Writable_Stream, WRITABLE_METHODS[:], WRITABLE_ROWS[:])
	of(.Writable_Writer, WRITER_METHODS[:], WRITER_ROWS[:])
	of(.Writable_Controller, SINK_METHODS[:], SINK_ROWS[:])
	of(.Transform_Stream, {}, TRANSFORM_ROWS[:])
	of(.Transform_Controller, TRANSFORM_METHODS[:], TRANSFORM_CONTROLLER_ROWS[:])
	of(.Text_Decoder_Stream, {}, TEXT_STREAM_ROWS[:])
	of(.Text_Encoder_Stream, {}, TEXT_STREAM_ROWS[:3])
	of(.Named_Node_Map, ATTRS_METHODS[:], ATTRS_ROWS[:])
	of(.Dom_Exception, {}, ERROR_ROWS[:])
	of(.Dom_Implementation, IMPLEMENTATION_METHODS[:], {})
	of(.Dom_Parser, PARSER_METHODS[:], {})
	of(.Tree_Walker, WALKER_METHODS[:], WALKER_ROWS[:])
	of(.Node_Iterator, ITERATOR_METHODS[:], ITERATOR_ROWS[:])
	of(.Abstract_Range, {}, RANGE_ROWS[:5])
	of(.Range, RANGE_METHODS[:], RANGE_ROWS[5:])
	of(.Selection, SELECTION_METHODS[:], SELECTION_ROWS[:])
	of(.Abort_Controller, CONTROLLER_METHODS[:], CONTROLLER_ROWS[:])
	of(.Abort_Signal, SIGNAL_METHODS[:], SIGNAL_ROWS[:])
	of(.Media_Query_List, MEDIA_METHODS[:], MEDIA_ROWS[:])
	of(.Window, WINDOW_METHODS[:], WINDOW_ROWS[:])
	of(.Location, LOCATION_METHODS[:], LOCATION_ROWS[:])
	of(.History, HISTORY_METHODS[:], HISTORY_ROWS[:])
	of(.Navigator, NAVIGATOR_METHODS[:], NAVIGATOR_ROWS[:])
	of(.Performance, PERFORMANCE_METHODS[:], PERFORMANCE_ROWS[:])
	of(.Performance_Entry, ENTRY_METHODS[:], {})
	of(.Performance_Observer, WATCHER_METHODS[:], {})
	of(.Performance_List, WATCHED_METHODS[:], {})
	of(.Path, PATH_METHODS[:], {})
	of(.Context_2D, CONTEXT_METHODS[:], CONTEXT_ROWS[:])
	of(.Offscreen_Context, CONTEXT_METHODS[:], {})
	classes[.Offscreen_Context].accessors = classes[.Context_2D].accessors
	of(.Offscreen_Canvas, OFFSCREEN_METHODS[:], OFFSCREEN_ROWS[:])
	of(.Video_Frame, VIDEO_FRAME_METHODS[:], VIDEO_FRAME_ROWS[:])
	of(.Video_Space, VIDEO_SPACE_METHODS[:], VIDEO_SPACE_ROWS[:])
	of(.Canvas_Gradient, GRADIENT_METHODS[:], {})
	of(.Canvas_Pattern, PATTERN_METHODS[:], {})
	of(.Image_Data, {}, PIXELS_ROWS[:])
	of(.File_Reader, FILE_READER_METHODS[:], FILE_READER_ROWS[:])
	of(.Message_Channel, {}, CHANNEL_ROWS[:])
	of(.Message_Port, PORT_METHODS[:], {})
	of(.Web_Socket, SOCKET_METHODS[:], SOCKET_ROWS[:])
	of(.Animation, ANIMATION_METHODS[:], ANIMATION_ROWS[:])
	of(.Css_Transition, {}, TRANSITION_ROWS[:])
	of(.Animation_Effect, EFFECT_METHODS[:], {})
	of(.Keyframe_Effect, KEYFRAME_METHODS[:], KEYFRAME_ROWS[:])
	of(.Animation_Timeline, {}, TIMELINE_ROWS[:])
	of(.Text_List, NAMES_METHODS[:], NAMES_ROWS[:])
	of(.Base_Factory, FACTORY_METHODS[:], {})
	of(.Base_Request, {}, REQUEST_BASE_ROWS[:])
	of(.Base_Open_Request, {}, {})
	of(.Base_Link, LINK_BASE_METHODS[:], LINK_BASE_ROWS[:])
	of(.Base_Transaction, TX_METHODS[:], TX_ROWS[:])
	of(.Base_Store, STORE_METHODS[:], STORE_ROWS[:])
	of(.Base_Index, INDEX_METHODS[:], INDEX_ROWS[:])
	of(.Base_Cursor, CURSOR_METHODS[:], CURSOR_ROWS[:])
	of(.Base_Cursor_Value, {}, CURSOR_VALUE_ROWS[:])
	of(.Base_Range, RANGE_KEY_METHODS[:], RANGE_KEY_ROWS[:])
	classes[.Base_Range].statics = RANGE_KEY_STATICS[:]
	classes[.Text_List].lists = .Items
	of(.Worker, WORKER_METHODS[:], {})
	of(.Worker_Scope, SCOPE_METHODS[:], SCOPE_ROWS[:])
	of(.Sight_Observer, SIGHT_METHODS[:], SIGHT_ROWS[:])
	of(.Seen_Entry, {}, SEEN_ROWS[:])
	of(.Resize_Observer, SIGHT_METHODS[:3], {})
	of(.Resized_Entry, {}, RESIZED_ROWS[:])
	of(.Storage, STORAGE_METHODS[:], STORAGE_ROWS[:])
	of(.Mutation_Observer, OBSERVER_METHODS[:], {})
	of(.Mutation_Record, {}, RECORD_ROWS[:])
	of(.Headers, HEADERS_METHODS[:], {})
	of(.Request, REQUEST_METHODS[:], REQUEST_ROWS[:])
	of(.Response, RESPONSE_METHODS[:], RESPONSE_ROWS[:])
	of(.Form_Data, FORM_DATA_METHODS[:], {})
	of(.Blob, BLOB_METHODS[:], BLOB_ROWS[:])
	of(.Subtle_Crypto, SUBTLE_METHODS[:], {})
	of(.Crypto_Key, {}, KEY_ROWS[:])
	of(.File, {}, FILE_ROWS[:])
	of(.Xhr_Target, {}, {})
	of(.Xhr, XHR_METHODS[:], XHR_ROWS[:])
	of(.Event, EVENT_METHODS[:], EVENT_ROWS[:])
	for which in Interface.Custom_Event ..= Interface.Drag_Event {
		methods := EVENT_MORE_METHODS[:]
		#partial switch which {
		case .Custom_Event:   methods = methods[0:1]
		case .Ui_Event:       methods = methods[1:2]
		case .Mouse_Event:    methods = methods[2:3]
		case .Keyboard_Event: methods = methods[3:4]
		case: methods = {}
		}
		of(which, methods, {})
	}
	for which in Interface.Event ..= Interface.Drag_Event {
		maker(which, event_construct, 1)
	}
	maker(.Mutation_Observer, observer_construct, 1)
	maker(.Headers, headers_construct)
	maker(.Css_Sheet, sheet_construct)
	maker(.Message_Channel, channel_construct)
	maker(.Web_Socket, socket_construct, 1)
	maker(.Worker, worker_construct, 1)
	maker(.Animation, animation_construct)
	maker(.Keyframe_Effect, effect_construct, 2)
	classes[.Web_Socket].constants = SOCKET_CONSTANTS[:]
	maker(.Dom_Rect, rect_construct)
	maker(.Range, range_construct)
	maker(.Static_Range, static_range_construct, 1)
	maker(.Sight_Observer, intersection_construct, 1)
	maker(.Resize_Observer, resize_construct, 1)
	maker(.Request, request_construct, 1)
	maker(.Response, response_construct)
	maker(.Form_Data, form_construct)
	maker(.Blob, blob_construct)
	maker(.File, file_construct, 2)
	maker(.Xhr, xhr_construct)
	maker(.Event_Target, target_construct)
	maker(.Html_Element, html_construct)
	maker(.Document, document_construct)
	maker(.Text, text_construct)
	maker(.Image_Maker, image_construct)
	maker(.Audio_Maker, audio_construct)
	maker(.Option_Maker, option_construct)
	maker(.File_Reader, file_reader_construct)
	maker(.Path, path_construct)
	maker(.Image_Data, pixels_construct, 2)
	maker(.Offscreen_Canvas, offscreen_construct, 2)
	maker(.Video_Frame, video_frame_construct, 1)
	maker(.Video_Space, video_space_construct)
	maker(.Performance_Observer, watcher_construct, 1)
	classes[.Performance_Observer].static_accessors = WATCHER_STATICS[:]
	classes[.File_Reader].constants = FILE_READER_CONSTANTS[:]
	classes[.Media].constants = PLAYER_CONSTANTS[:]
	classes[.Media_Error].constants = MEDIA_ERROR_CONSTANTS[:]
	maker(.Vtt_Cue, cue_construct, 3)
	classes[.Track].constants = TRACK_ELEMENT_CONSTANTS[:]
	maker(.Comment, comment_construct)
	maker(.Fragment, fragment_construct)
	maker(.Dom_Exception, error_construct)
	maker(.Dom_Parser, parser_construct)
	maker(.Abort_Controller, controller_construct)
	maker(.Readable_Stream, readable_construct)
	maker(.Readable_Reader, reader_construct, 1)
	maker(.Count_Strategy, strategy_construct, 1)
	maker(.Byte_Strategy, strategy_construct, 1)
	maker(.Writable_Stream, writable_construct)
	maker(.Writable_Writer, writer_construct, 1)
	maker(.Transform_Stream, transform_construct)
	maker(.Text_Decoder_Stream, text_decoder_construct)
	maker(.Text_Encoder_Stream, text_encoder_construct)
	classes[.Readable_Stream].statics = READABLE_STATICS[:]
	classes[.Readable_Stream].iterates_async = "values"
	classes[.Readable_Iterator].above = .Async_Iterator_Base
	classes[.Abort_Signal].statics = SIGNAL_STATICS[:]
	classes[.Response].statics = RESPONSE_STATICS[:]
	classes[.Xhr].constants = XHR_CONSTANTS[:]
	classes[.Css_Rule].constants = RULE_CONSTANTS[:]
	classes[.Headers].iterates = "entries"
	classes[.Custom_State_Set].iterates = "values"
	classes[.Font_Face_Set].iterates = "values"
	classes[.Form_Data].iterates = "entries"
	classes[.Dom_Exception].above = .Error
	classes[.Node].constants = NODE_CONSTANTS[:]
	classes[.Range].constants = RANGE_CONSTANTS[:]
	classes[.Event].constants = EVENT_CONSTANTS[:]
	classes[.Node_Filter].constants = FILTER_CONSTANTS[:]
	classes[.Dom_Exception].constants = ERROR_CONSTANTS[:]
	classes[.Node_List].lists = .All
	classes[.Dom_Token_List].lists = .All
	classes[.Html_Collection].lists = .Items
	classes[.Named_Node_Map].lists = .Items
	classes[.Style_Declaration].lists = .Items
}

// The parts that several classes share are written out in each, as a class has one list of methods.
@(private)
TARGET_METHODS := [?]js.Method{{"addEventListener", target_add, 2}, {"dispatchEvent", target_dispatch, 1}, {"removeEventListener", target_remove, 2}}

@(private)
NODE_METHODS := [?]js.Method {
	{"appendChild", node_append_child, 1}, {"cloneNode", node_clone, 0}, {"compareDocumentPosition", node_compare, 1}, {"contains", node_contains, 1},
	{"getRootNode", node_get_root, 0}, {"hasChildNodes", node_has_child_nodes, 0}, {"insertBefore", node_insert_before, 2},
	{"isDefaultNamespace", node_is_default_space, 1}, {"isEqualNode", node_is_equal, 1}, {"isSameNode", node_is_same, 1},
	{"lookupNamespaceURI", node_lookup_space, 1}, {"lookupPrefix", node_lookup_prefix, 1}, {"normalize", node_normalize, 0},
	{"removeChild", node_remove_child, 1}, {"replaceChild", node_replace_child, 2},
}
@(private)
NODE_ROWS := [?]js.Accessor_Row {
	{"nodeType", node_get, nil, i32(Node_Get.Type)}, {"nodeName", node_get, nil, i32(Node_Get.Name)}, {"baseURI", node_get, nil, i32(Node_Get.Base)},
	{"isConnected", node_get, nil, i32(Node_Get.Is_Connected)}, {"ownerDocument", node_get, nil, i32(Node_Get.Owner)},
	{"parentNode", node_get, nil, i32(Node_Get.Parent)}, {"parentElement", node_get, nil, i32(Node_Get.Parent_Element)},
	{"childNodes", node_get, nil, i32(Node_Get.Kids)}, {"firstChild", node_get, nil, i32(Node_Get.First)}, {"lastChild", node_get, nil, i32(Node_Get.Last)},
	{"previousSibling", node_get, nil, i32(Node_Get.Before)}, {"nextSibling", node_get, nil, i32(Node_Get.Next)},
	{"nodeValue", node_get, node_value_set, i32(Node_Get.Value)}, {"textContent", node_get, node_value_set, i32(Node_Get.Text)},
}
@(private)
NODE_CONSTANTS := [?]js.Constant {
	{"ELEMENT_NODE", 1}, {"ATTRIBUTE_NODE", 2}, {"TEXT_NODE", 3}, {"CDATA_SECTION_NODE", 4}, {"ENTITY_REFERENCE_NODE", 5}, {"ENTITY_NODE", 6},
	{"PROCESSING_INSTRUCTION_NODE", 7}, {"COMMENT_NODE", 8}, {"DOCUMENT_NODE", 9}, {"DOCUMENT_TYPE_NODE", 10}, {"DOCUMENT_FRAGMENT_NODE", 11},
	{"NOTATION_NODE", 12}, {"DOCUMENT_POSITION_DISCONNECTED", 1}, {"DOCUMENT_POSITION_PRECEDING", 2}, {"DOCUMENT_POSITION_FOLLOWING", 4},
	{"DOCUMENT_POSITION_CONTAINS", 8}, {"DOCUMENT_POSITION_CONTAINED_BY", 16}, {"DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC", 32},
}

@(private)
ATTR_ROWS := [?]js.Accessor_Row {
	{"name", attr_get, nil, i32(Attr_Get.Name)}, {"localName", attr_get, nil, i32(Attr_Get.Local)}, {"nodeName", attr_get, nil, i32(Attr_Get.Name)},
	{"value", attr_get, attr_set, i32(Attr_Get.Value)}, {"nodeValue", attr_get, attr_set, i32(Attr_Get.Value)},
	{"textContent", attr_get, attr_set, i32(Attr_Get.Value)}, {"ownerElement", attr_get, nil, i32(Attr_Get.Element)},
	{"specified", attr_get, nil, i32(Attr_Get.Specified)}, {"nodeType", attr_get, nil, i32(Attr_Get.Type)},
	{"prefix", attr_get, nil, i32(Attr_Get.Prefix)}, {"namespaceURI", attr_get, nil, i32(Attr_Get.Space)},
}

@(private)
ITERATOR_METHODS := [?]js.Method{{"detach", iterator_detach, 0}, {"nextNode", iterator_next, 0}, {"previousNode", iterator_back, 0}}
@(private)
ITERATOR_ROWS := [?]js.Accessor_Row {
	{"root", iterator_get, nil, 0}, {"whatToShow", iterator_get, nil, 1}, {"filter", iterator_get, nil, 2}, {"referenceNode", iterator_get, nil, 3},
	{"pointerBeforeReferenceNode", iterator_get, nil, 5},
}
@(private)
RANGE_METHODS := [?]js.Method {
	{"cloneContents", range_clone_contents, 0}, {"cloneRange", range_clone, 0}, {"collapse", range_collapse, 0},
	{"compareBoundaryPoints", range_compare, 2}, {"comparePoint", range_compare_point, 2}, {"createContextualFragment", range_markup, 1},
	{"deleteContents", range_delete, 0}, {"detach", range_detach, 0}, {"extractContents", range_extract, 0},
	{"getBoundingClientRect", range_get_rect, 0}, {"getClientRects", range_get_rects, 0}, {"insertNode", range_insert_node, 1},
	{"intersectsNode", range_intersects, 1}, {"isPointInRange", range_has_point, 2}, {"selectNode", range_select_node, 1},
	{"selectNodeContents", range_select_contents, 1}, {"setEnd", range_set_end, 2}, {"setEndAfter", range_end_after, 1},
	{"setEndBefore", range_end_before, 1}, {"setStart", range_set_start, 2}, {"setStartAfter", range_start_after, 1},
	{"setStartBefore", range_start_before, 1}, {"surroundContents", range_surround, 1}, {"toString", range_text, 0},
}
@(private)
RANGE_ROWS := [?]js.Accessor_Row { // the last one is not for a StaticRange
	{"startContainer", range_get, nil, 0}, {"startOffset", range_get, nil, 1}, {"endContainer", range_get, nil, 2}, {"endOffset", range_get, nil, 3},
	{"collapsed", range_get, nil, 4}, {"commonAncestorContainer", range_get, nil, 5},
}
@(private)
RANGE_CONSTANTS := [?]js.Constant{{"START_TO_START", 0}, {"START_TO_END", 1}, {"END_TO_END", 2}, {"END_TO_START", 3}}
@(private)
SELECTION_METHODS := [?]js.Method {
	{"addRange", selection_add_range, 1}, {"collapse", selection_collapse, 1}, {"collapseToEnd", selection_to_end, 0},
	{"collapseToStart", selection_to_start, 0}, {"containsNode", selection_contains, 1}, {"deleteFromDocument", selection_delete, 0},
	{"empty", selection_clear, 0}, {"extend", selection_extend, 1}, {"getRangeAt", selection_get_range, 1},
	{"removeAllRanges", selection_clear, 0}, {"removeRange", selection_remove_range, 1}, {"selectAllChildren", selection_select_all, 1},
	{"setBaseAndExtent", selection_set_both, 4}, {"setPosition", selection_collapse, 1}, {"toString", selection_text, 0},
}
@(private)
SELECTION_ROWS := [?]js.Accessor_Row {
	{"anchorNode", selection_get, nil, i32(Selection_Get.Anchor)}, {"anchorOffset", selection_get, nil, i32(Selection_Get.Anchor_Offset)},
	{"focusNode", selection_get, nil, i32(Selection_Get.Focus)}, {"focusOffset", selection_get, nil, i32(Selection_Get.Focus_Offset)},
	{"isCollapsed", selection_get, nil, i32(Selection_Get.Collapsed)}, {"rangeCount", selection_get, nil, i32(Selection_Get.Count)},
	{"type", selection_get, nil, i32(Selection_Get.Type)}, {"direction", selection_get, nil, i32(Selection_Get.Direction)},
}

@(private)
CHILD_METHODS := [?]js.Method{{"after", node_after, 0}, {"before", node_before, 0}, {"remove", node_remove, 0}, {"replaceWith", node_replace_with, 0}}
@(private)
DATA_METHODS := [?]js.Method {
	{"afterHTML", node_after_html, 1}, {"afterHTMLUnsafe", node_after_html_unsafe, 1}, {"beforeHTML", node_before_html, 1},
	{"beforeHTMLUnsafe", node_before_html_unsafe, 1}, {"replaceWithHTML", node_replace_with_html, 1},
	{"replaceWithHTMLUnsafe", node_replace_with_html_unsafe, 1},
	{"after", node_after, 0}, {"appendData", data_append, 1}, {"before", node_before, 0}, {"deleteData", data_delete, 2}, {"insertData", data_insert, 2},
	{"remove", node_remove, 0}, {"replaceData", data_replace, 3}, {"replaceWith", node_replace_with, 0}, {"substringData", data_substring, 2},
}
@(private)
DATA_ROWS := [?]js.Accessor_Row {
	{"data", data_get, data_put, 0}, {"length", data_length, nil, 0}, {"nextElementSibling", node_get, nil, i32(Node_Get.Next_Element)},
	{"previousElementSibling", node_get, nil, i32(Node_Get.Before_Element)},
}
@(private)
TEXT_METHODS := [?]js.Method{{"splitText", text_split, 1}}
@(private)
TEXT_ROWS := [?]js.Accessor_Row{{"assignedSlot", node_get_slot, nil, 0}, {"wholeText", text_whole, nil, 0}}
@(private)
INSTRUCTION_METHODS := [?]js.Method {
	{"getAttribute", instruction_get_attribute, 1}, {"getAttributeNames", instruction_get_names, 0}, {"hasAttribute", instruction_has_attribute, 1},
	{"hasAttributes", instruction_has_attributes, 0}, {"removeAttribute", instruction_remove_attribute, 1},
	{"setAttribute", instruction_set_attribute, 2}, {"toggleAttribute", instruction_toggle_attribute, 1},
}
@(private)
INSTRUCTION_ROWS := [?]js.Accessor_Row{{"target", node_get, nil, i32(Node_Get.Name)}}
@(private)
DOCTYPE_ROWS := [?]js.Accessor_Row{{"name", node_get, nil, i32(Node_Get.Name)}, {"publicId", doctype_get, nil, 0}, {"systemId", doctype_get, nil, 1}}

@(private)
PARENT_METHODS := [?]js.Method {
	{"append", node_append, 0}, {"getElementById", node_get_by_id, 1}, {"prepend", node_prepend, 0}, {"querySelector", node_query, 1},
	{"querySelectorAll", node_query_all, 1}, {"replaceChildren", node_replace_children, 0},
}
@(private)
PARENT_ROWS := [?]js.Accessor_Row {
	{"childElementCount", node_get, nil, i32(Node_Get.Element_Count)}, {"children", node_get, nil, i32(Node_Get.Children)},
	{"firstElementChild", node_get, nil, i32(Node_Get.First_Element)}, {"lastElementChild", node_get, nil, i32(Node_Get.Last_Element)},
}

@(private)
SHADOW_METHODS := [?]js.Method {
	{"elementFromPoint", document_from_point, 2}, {"getHTML", node_get_html, 0},
	{"appendHTML", node_append_html, 1}, {"appendHTMLUnsafe", node_append_html_unsafe, 1}, {"prependHTML", node_prepend_html, 1},
	{"prependHTMLUnsafe", node_prepend_html_unsafe, 1}, {"setHTML", node_set_html, 1}, {"setHTMLUnsafe", node_set_html_unsafe, 1},
}
@(private)
SHADOW_ROWS := [?]js.Accessor_Row {
	{"activeElement", shadow_get, nil, i32(Shadow_Get.Active)}, {"adoptedStyleSheets", shadow_get_adopted, shadow_set_adopted, 0},
	{"clonable", shadow_get, nil, i32(Shadow_Get.Clonable)}, {"delegatesFocus", shadow_get, nil, i32(Shadow_Get.Delegates)},
	{"host", shadow_get, nil, i32(Shadow_Get.Host)}, {"innerHTML", shadow_get, shadow_set, i32(Shadow_Get.Markup)},
	{"mode", shadow_get, nil, i32(Shadow_Get.Mode)}, {"serializable", shadow_get, nil, i32(Shadow_Get.Serializable)},
	{"slotAssignment", shadow_get, nil, i32(Shadow_Get.Assignment)}, {"styleSheets", document_get_sheets, nil, 0},
}
@(private)
SLOT_METHODS := [?]js.Method{{"assign", nothing, 0}, {"assignedElements", slot_elements, 0}, {"assignedNodes", slot_nodes, 0}}

@(private)
ANIMATION_METHODS := [?]js.Method {
	{"cancel", animation_cancel, 0}, {"commitStyles", animation_commit, 0}, {"finish", animation_finish, 0}, {"pause", animation_pause, 0},
	{"persist", animation_persist, 0}, {"play", animation_play_native, 0}, {"reverse", animation_reverse, 0}, {"updatePlaybackRate", animation_update_rate, 1},
}
@(private)
ANIMATION_ROWS := [?]js.Accessor_Row {
	{"id", animation_get, animation_set, i32(Animation_Get.Id)}, {"effect", animation_get, animation_set, i32(Animation_Get.Effect)},
	{"timeline", animation_get, nil, i32(Animation_Get.Timeline)}, {"startTime", animation_get, animation_set, i32(Animation_Get.Start)},
	{"currentTime", animation_get, animation_set, i32(Animation_Get.Time)}, {"playbackRate", animation_get, animation_set, i32(Animation_Get.Rate)},
	{"playState", animation_get, nil, i32(Animation_Get.State)}, {"replaceState", animation_get, nil, i32(Animation_Get.Replace)},
	{"pending", animation_get, nil, i32(Animation_Get.Pending)}, {"ready", animation_get, nil, i32(Animation_Get.Ready)},
	{"finished", animation_get, nil, i32(Animation_Get.Finished)},
}
@(private)
TRANSITION_ROWS := [?]js.Accessor_Row{{"transitionProperty", transition_get_property, nil, 0}}
@(private)
EFFECT_METHODS := [?]js.Method{{"getComputedTiming", effect_get_computed, 0}, {"getTiming", effect_get_timing, 0}, {"updateTiming", effect_update_timing, 0}}
@(private)
KEYFRAME_METHODS := [?]js.Method{{"getKeyframes", effect_get_frames, 0}, {"setKeyframes", effect_set_frames, 1}}
@(private)
KEYFRAME_ROWS := [?]js.Accessor_Row{{"target", effect_get, effect_set, F_TARGET}, {"pseudoElement", effect_get, effect_set, F_PSEUDO}, {"composite", effect_get, effect_set, F_COMPOSITE}}
@(private)
TIMELINE_ROWS := [?]js.Accessor_Row{{"currentTime", timeline_time, nil, 0}}

@(private)
DOCUMENT_METHODS := [?]js.Method {
	{"getAnimations", node_get_animations, 0},
	{"adoptNode", document_adopt, 1}, {"append", node_append, 0}, {"close", nothing, 0}, {"createAttribute", document_create_attribute, 1}, {"createAttributeNS", document_create_attribute_ns, 2}, {"createCDATASection", document_create_cdata, 1},
	{"createComment", document_create_comment, 1}, {"createDocumentFragment", document_create_fragment, 0}, {"createElement", document_create_element, 1},
	{"createElementNS", document_create_element_ns, 2}, {"createEvent", document_create_event, 1}, {"createTextNode", document_create_text, 1},
	{"createProcessingInstruction", document_create_instruction, 2}, {"createTreeWalker", document_create_walker, 1}, {"createNodeIterator", document_create_iterator, 1},
	{"createRange", document_create_range, 0}, {"getSelection", document_get_selection, 0}, {"getElementById", node_get_by_id, 1}, {"getElementsByClassName", node_get_by_class, 1},
	{"execCommand", document_exec_command, 1}, {"queryCommandEnabled", document_query_enabled, 1}, {"queryCommandIndeterm", document_query_mixed, 1},
	{"queryCommandState", document_query_state, 1}, {"queryCommandSupported", document_query_supported, 1}, {"queryCommandValue", document_query_value, 1},
	{"getElementsByName", node_get_by_name, 1}, {"getElementsByTagName", node_get_by_tag, 1}, {"getElementsByTagNameNS", node_get_by_tag_ns, 2},
	{"hasFocus", always_true, 0}, {"importNode", document_import, 1}, {"prepend", node_prepend, 0}, {"querySelector", node_query, 1},
	{"querySelectorAll", node_query_all, 1}, {"replaceChildren", node_replace_children, 0}, {"elementFromPoint", document_from_point, 2}, {"write", nothing, 0}, {"writeln", nothing, 0},
}
@(private)
DOCUMENT_ROWS := [?]js.Accessor_Row {
	{"adoptedStyleSheets", document_get_adopted, document_set_adopted, 0}, {"styleSheets", document_get_sheets, nil, 0},
	{"fonts", document_get_fonts, nil, 0}, {"timeline", document_get_timeline, nil, 0},
	{"URL", document_get, nil, i32(Document_Get.Url)}, {"activeElement", document_get, nil, i32(Document_Get.Active)},
	{"anchors", node_get_list, nil, i32(List.Anchors)}, {"body", document_get, document_set, i32(Document_Get.Body)},
	{"characterSet", document_get, nil, i32(Document_Get.Charset)}, {"charset", document_get, nil, i32(Document_Get.Charset)},
	{"childElementCount", node_get, nil, i32(Node_Get.Element_Count)}, {"children", node_get, nil, i32(Node_Get.Children)},
	{"compatMode", document_get, nil, i32(Document_Get.Compat)}, {"contentType", document_get, nil, i32(Document_Get.Type)},
	{"cookie", cookie_get, cookie_set, 0}, {"currentScript", document_get, nil, i32(Document_Get.Script)},
	{"defaultView", document_get, nil, i32(Document_Get.Window)}, {"designMode", document_get_design, document_set_design, 0}, {"doctype", document_get, nil, i32(Document_Get.Doctype)},
	{"documentElement", document_get, nil, i32(Document_Get.Element)}, {"documentURI", document_get, nil, i32(Document_Get.Url)},
	{"domain", document_get, nil, i32(Document_Get.Domain)}, {"embeds", node_get_list, nil, i32(List.Embeds)},
	{"firstElementChild", node_get, nil, i32(Node_Get.First_Element)}, {"forms", node_get_list, nil, i32(List.Forms)},
	{"head", document_get, nil, i32(Document_Get.Head)}, {"hidden", document_get, nil, i32(Document_Get.Hidden)},
	{"images", node_get_list, nil, i32(List.Images)}, {"implementation", document_get, nil, i32(Document_Get.Implementation)},
	{"inputEncoding", document_get, nil, i32(Document_Get.Charset)}, {"lastElementChild", node_get, nil, i32(Node_Get.Last_Element)},
	{"links", node_get_list, nil, i32(List.Links)}, {"location", document_get, document_set, i32(Document_Get.Location)},
	{"plugins", node_get_list, nil, i32(List.Embeds)}, {"readyState", document_get, nil, i32(Document_Get.Ready)},
	{"referrer", document_get, nil, i32(Document_Get.Referrer)}, {"scripts", node_get_list, nil, i32(List.Scripts)},
	{"scrollingElement", document_get, nil, i32(Document_Get.Scrolling)}, {"title", document_get, document_set, i32(Document_Get.Title)}, {"visibilityState", document_get, nil, i32(Document_Get.Visibility)},
}

@(private)
ELEMENT_METHODS := [?]js.Method {
	{"appendHTML", node_append_html, 1}, {"appendHTMLUnsafe", node_append_html_unsafe, 1}, {"prependHTML", node_prepend_html, 1},
	{"prependHTMLUnsafe", node_prepend_html_unsafe, 1}, {"setHTML", node_set_html, 1}, {"setHTMLUnsafe", node_set_html_unsafe, 1},
	{"afterHTML", node_after_html, 1}, {"afterHTMLUnsafe", node_after_html_unsafe, 1}, {"beforeHTML", node_before_html, 1},
	{"beforeHTMLUnsafe", node_before_html_unsafe, 1}, {"replaceWithHTML", node_replace_with_html, 1},
	{"replaceWithHTMLUnsafe", node_replace_with_html_unsafe, 1},
	{"animate", element_animate, 1}, {"getAnimations", node_get_animations, 0},
	{"after", node_after, 0}, {"append", node_append, 0}, {"attachShadow", element_attach_shadow, 1}, {"getHTML", node_get_html, 0}, {"before", node_before, 0}, {"closest", element_closest, 1},
	{"getAttribute", element_get_attribute, 1}, {"getAttributeNS", element_get_attribute_ns, 2}, {"getAttributeNames", element_get_attribute_names, 0},
	{"getAttributeNode", element_get_attribute_node, 1}, {"getAttributeNodeNS", element_get_attribute_node_ns, 2}, {"getElementsByClassName", node_get_by_class, 1}, {"getElementsByTagName", node_get_by_tag, 1},
	{"getElementsByTagNameNS", node_get_by_tag_ns, 2}, {"hasAttribute", element_has_attribute, 1}, {"hasAttributeNS", element_has_attribute_ns, 2},
	{"hasAttributes", element_has_attributes, 0}, {"insertAdjacentElement", element_insert_beside, 2}, {"insertAdjacentHTML", element_insert_html, 2},
	{"insertAdjacentText", element_insert_text, 2}, {"matches", element_matches, 1}, {"prepend", node_prepend, 0}, {"querySelector", node_query, 1},
	{"querySelectorAll", node_query_all, 1}, {"remove", node_remove, 0}, {"removeAttribute", element_remove_attribute, 1},
	{"removeAttributeNS", element_remove_attribute_ns, 2}, {"removeAttributeNode", element_remove_attribute_node, 1},
	{"replaceChildren", node_replace_children, 0}, {"replaceWith", node_replace_with, 0}, {"setAttribute", element_set_attribute, 2},
	{"setAttributeNS", element_set_attribute_ns, 3}, {"setAttributeNode", element_set_attribute_node, 1}, {"setAttributeNodeNS", element_set_attribute_node, 1},
	{"getBoundingClientRect", element_get_rect, 0}, {"getClientRects", element_get_rects, 0}, {"scroll", element_scroll_to, 0},
	{"scrollBy", element_scroll_by, 0}, {"scrollIntoView", element_scroll_into_view, 0}, {"scrollTo", element_scroll_to, 0},
	{"toggleAttribute", element_toggle_attribute, 1}, {"webkitMatchesSelector", element_matches, 1},
}
@(private)
ELEMENT_ROWS := [?]js.Accessor_Row {
	{"tagName", element_get, nil, 0}, {"localName", element_get, nil, 1}, {"namespaceURI", element_get, nil, 2}, {"prefix", element_get, nil, 5},
	{"assignedSlot", node_get_slot, nil, 0}, {"shadowRoot", element_get_shadow, nil, 0},
	{"attributes", element_get_attributes, nil, 0}, {"classList", element_get_tokens, element_set_tokens, 0},
	{"innerHTML", element_get_inner, element_set_inner, 0}, {"outerHTML", element_get_outer, element_set_outer, 0},
	{"childElementCount", node_get, nil, i32(Node_Get.Element_Count)}, {"children", node_get, nil, i32(Node_Get.Children)},
	{"firstElementChild", node_get, nil, i32(Node_Get.First_Element)}, {"lastElementChild", node_get, nil, i32(Node_Get.Last_Element)},
	{"nextElementSibling", node_get, nil, i32(Node_Get.Next_Element)}, {"previousElementSibling", node_get, nil, i32(Node_Get.Before_Element)},
	{"clientLeft", size_get, nil, i32(Size_Get.Client_Left)}, {"clientTop", size_get, nil, i32(Size_Get.Client_Top)},
	{"clientWidth", size_get, nil, i32(Size_Get.Client_Width)}, {"clientHeight", size_get, nil, i32(Size_Get.Client_Height)},
	{"scrollWidth", size_get, nil, i32(Size_Get.Scroll_Width)}, {"scrollHeight", size_get, nil, i32(Size_Get.Scroll_Height)},
	{"scrollLeft", size_get, size_set, i32(Size_Get.Scroll_Left)}, {"scrollTop", size_get, size_set, i32(Size_Get.Scroll_Top)},
}
@(private)
HTML_METHODS := [?]js.Method{{"attachInternals", element_attach_internals, 0}, {"blur", element_blur, 0}, {"click", element_click, 0}, {"focus", element_focus, 0},
	{"hidePopover", element_hide_popover, 0}, {"showPopover", element_show_popover, 0}, {"togglePopover", element_toggle_popover, 0},
}
@(private)
HTML_ROWS := [?]js.Accessor_Row {
	{"offsetLeft", size_get, nil, i32(Size_Get.Offset_Left)}, {"offsetTop", size_get, nil, i32(Size_Get.Offset_Top)},
	{"offsetWidth", size_get, nil, i32(Size_Get.Offset_Width)}, {"offsetHeight", size_get, nil, i32(Size_Get.Offset_Height)},
	{"offsetParent", size_get, nil, i32(Size_Get.Offset_Parent)},
	{"contentEditable", element_get_editable, element_set_editable, 0}, {"isContentEditable", element_is_editable, nil, 0},
	{"dataset", element_get_dataset, nil, 0}, {"innerText", element_get_inner_text, element_set_inner_text, 0},
	{"outerText", element_get_inner_text, nil, 0}, {"style", element_get_style, element_set_style, 0}, {"tabIndex", element_get, element_set, 4},
	{"popover", element_get_popover, element_set_popover, 0},
}
@(private)
SVG_ROWS := [?]js.Accessor_Row{{"dataset", element_get_dataset, nil, 0}, {"style", element_get_style, element_set_style, 0}, {"tabIndex", element_get, element_set, 4}}
@(private)
LINKED_ROWS := [?]js.Accessor_Row{{"sheet", element_get_sheet, nil, 0}, {"relList", element_get_tokens, element_set_tokens, 1}}
@(private)
SHEET_ROWS := [?]js.Accessor_Row {
	{"disabled", sheet_get, sheet_set_disabled, i32(Sheet_Get.Disabled)}, {"href", sheet_get, nil, i32(Sheet_Get.Href)},
	{"media", sheet_get, nil, i32(Sheet_Get.Media)}, {"ownerNode", sheet_get, nil, i32(Sheet_Get.Owner)},
	{"parentStyleSheet", sheet_get, nil, i32(Sheet_Get.Parent)}, {"title", sheet_get, nil, i32(Sheet_Get.Title)}, {"type", sheet_get, nil, i32(Sheet_Get.Type)},
}
@(private)
CSS_SHEET_ROWS := [?]js.Accessor_Row {
	{"cssRules", sheet_get, nil, i32(Sheet_Get.Rules)}, {"ownerRule", sheet_get, nil, i32(Sheet_Get.Parent)}, {"rules", sheet_get, nil, i32(Sheet_Get.Rules)},
}
@(private)
CSS_SHEET_METHODS := [?]js.Method {
	{"deleteRule", rules_delete, 1}, {"insertRule", rules_insert, 1}, {"replace", sheet_replace, 1}, {"replaceSync", sheet_replace_now, 1},
}
@(private)
RULE_ROWS := [?]js.Accessor_Row {
	{"cssText", rule_get, nil, i32(Rule_Get.Text)}, {"parentRule", rule_get, nil, i32(Rule_Get.Parent)},
	{"parentStyleSheet", rule_get, nil, i32(Rule_Get.Sheet)}, {"type", rule_get, nil, i32(Rule_Get.Type)},
}
@(private)
STYLE_RULE_ROWS := [?]js.Accessor_Row{{"style", rule_get, rule_set, i32(Rule_Get.Style)}, {"selectorText", rule_get, rule_set, i32(Rule_Get.Selector)}}
@(private)
KEYFRAME_RULE_ROWS := [?]js.Accessor_Row{{"style", rule_get, rule_set, i32(Rule_Get.Style)}, {"keyText", rule_get, rule_set, i32(Rule_Get.Selector)}}
@(private)
GROUP_RULE_METHODS := [?]js.Method{{"deleteRule", rules_delete, 1}, {"insertRule", rules_insert, 1}}
@(private)
GROUP_RULE_ROWS := [?]js.Accessor_Row{{"cssRules", rule_get, nil, i32(Rule_Get.Rules)}}
@(private)
MEDIA_RULE_ROWS := [?]js.Accessor_Row{{"conditionText", rule_get, nil, i32(Rule_Get.Condition)}, {"media", rule_get, nil, i32(Rule_Get.Media)}}
@(private)
KEYFRAMES_RULE_METHODS := [?]js.Method{{"appendRule", rules_insert, 1}}
@(private)
KEYFRAMES_RULE_ROWS := [?]js.Accessor_Row{{"cssRules", rule_get, nil, i32(Rule_Get.Rules)}, {"name", rule_get, nil, i32(Rule_Get.Name)}}
@(private)
RULE_CONSTANTS := [?]js.Constant {
	{"STYLE_RULE", 1}, {"CHARSET_RULE", 2}, {"IMPORT_RULE", 3}, {"MEDIA_RULE", 4}, {"FONT_FACE_RULE", 5}, {"PAGE_RULE", 6}, {"KEYFRAMES_RULE", 7},
	{"KEYFRAME_RULE", 8}, {"MARGIN_RULE", 9}, {"NAMESPACE_RULE", 10}, {"SUPPORTS_RULE", 12},
}
@(private)
LINK_ROWS := [?]js.Accessor_Row {
	{"relList", element_get_tokens, element_set_tokens, 1}, {"protocol", link_get, link_set, 1}, {"host", link_get, link_set, 2}, {"hostname", link_get, link_set, 3},
	{"port", link_get, link_set, 4}, {"pathname", link_get, link_set, 5}, {"search", link_get, link_set, 6}, {"hash", link_get, link_set, 7}, {"origin", link_get, nil, 8},
}
@(private)
LINK_METHODS := [?]js.Method{{"toString", link_text, 0}}
@(private)
SCRIPT_ROWS := [?]js.Accessor_Row{{"async", element_get, element_set, 3}, {"text", node_get, node_value_set, i32(Node_Get.Text)}}
@(private)
FORM_ROWS := [?]js.Accessor_Row{{"elements", node_get_list, nil, i32(List.Controls)}}
@(private)
FORM_METHODS := [?]js.Method{{"checkValidity", form_check_native, 0}, {"reportValidity", form_report_native, 0}, {"requestSubmit", form_request_submit, 0}, {"reset", form_reset, 0}, {"submit", form_submit, 0}}
@(private)
OWNED_ROWS := [?]js.Accessor_Row{{"form", control_get, nil, i32(Control_Get.Form)}, {"labels", control_get, nil, i32(Control_Get.Labels)}}
@(private)
BUTTON_ROWS := [?]js.Accessor_Row {
	{"form", control_get, nil, i32(Control_Get.Form)}, {"labels", control_get, nil, i32(Control_Get.Labels)},
	{"command", button_get_command, button_set_command, 0}, {"commandForElement", aim_get, aim_set, i32(Aim.Command)},
	{"popoverTargetElement", aim_get, aim_set, i32(Aim.Popover)}, {"type", button_get_type, button_set_type, 0},
}
@(private)
FIELDSET_ROWS := [?]js.Accessor_Row{{"elements", node_get_list, nil, i32(List.Fields)}, {"form", control_get, nil, i32(Control_Get.Form)}}
@(private)
LABEL_ROWS := [?]js.Accessor_Row{{"control", control_get, nil, i32(Control_Get.Label_Control)}, {"form", control_get, nil, i32(Control_Get.Label_Form)}}
@(private)
INPUT_ROWS := [?]js.Accessor_Row {
	{"checked", control_get, control_set, i32(Control_Get.Checked)}, {"form", control_get, nil, i32(Control_Get.Form)},
	{"labels", control_get, nil, i32(Control_Get.Labels)},
	{"selectionEnd", control_get, control_set, i32(Control_Get.End)}, {"selectionStart", control_get, control_set, i32(Control_Get.Start)},
	{"selectionDirection", control_get, control_set, i32(Control_Get.Way)},
	{"value", control_get, control_set, i32(Control_Get.Value)},
	{"popoverTargetElement", aim_get, aim_set, i32(Aim.Popover)},
}
@(private)
AREA_ROWS := [?]js.Accessor_Row {
	{"defaultValue", node_get, node_value_set, i32(Node_Get.Text)}, {"form", control_get, nil, i32(Control_Get.Form)},
	{"labels", control_get, nil, i32(Control_Get.Labels)},
	{"selectionEnd", control_get, control_set, i32(Control_Get.End)}, {"selectionStart", control_get, control_set, i32(Control_Get.Start)},
	{"selectionDirection", control_get, control_set, i32(Control_Get.Way)},
	{"type", control_get, nil, i32(Control_Get.Type)}, {"value", control_get, control_set, i32(Control_Get.Value)},
}
@(private)
CARET_METHODS := [?]js.Method {
	{"checkValidity", control_check_native, 0}, {"reportValidity", control_report_native, 0}, {"select", control_select, 0},
	{"setCustomValidity", control_set_custom, 1}, {"setSelectionRange", control_select_range, 2}, {"setRangeText", control_set_range, 1},
}
@(private)
DATALIST_ROWS := [?]js.Accessor_Row{{"options", node_get_list, nil, i32(List.Options)}}
@(private)
SELECT_ROWS := [?]js.Accessor_Row {
	{"form", control_get, nil, i32(Control_Get.Form)}, {"labels", control_get, nil, i32(Control_Get.Labels)},
	{"length", control_get, options_set_length, i32(Control_Get.Select_Length)}, {"selectedOptions", select_get_chosen, nil, 0},
	{"options", node_get_list, nil, i32(List.Options)}, {"selectedIndex", control_get, control_set, i32(Control_Get.Select_Index)},
	{"type", control_get, nil, i32(Control_Get.Type)}, {"value", control_get, control_set, i32(Control_Get.Select_Value)},
}
@(private)
OPTION_ROWS := [?]js.Accessor_Row {
	{"form", control_get, nil, i32(Control_Get.Form)}, {"index", control_get, nil, i32(Control_Get.Option_Index)},
	{"selected", control_get, control_set, i32(Control_Get.Option_Selected)}, {"text", option_get_text, node_value_set, i32(Node_Get.Text)},
	{"value", control_get, control_set, i32(Control_Get.Option_Value)}, {"label", control_get, control_set, i32(Control_Get.Option_Label)},
}
@(private)
METER_ROWS := [?]js.Accessor_Row {
	{"value", meter_get, gauge_set, i32(Gauge_Get.Value)}, {"min", meter_get, gauge_set, i32(Gauge_Get.Min)}, {"max", meter_get, gauge_set, i32(Gauge_Get.Max)},
	{"low", meter_get, gauge_set, i32(Gauge_Get.Low)}, {"high", meter_get, gauge_set, i32(Gauge_Get.High)}, {"optimum", meter_get, gauge_set, i32(Gauge_Get.Optimum)},
}
@(private)
PROGRESS_ROWS := [?]js.Accessor_Row {
	{"value", progress_get, gauge_set, i32(Gauge_Get.Value)}, {"max", progress_get, gauge_set, i32(Gauge_Get.Max)}, {"position", progress_get, nil, i32(Gauge_Get.Position)},
}
@(private)
OUTPUT_ROWS := [?]js.Accessor_Row {
	{"form", control_get, nil, i32(Control_Get.Form)}, {"htmlFor", element_get_tokens, element_set_tokens, 4}, {"labels", control_get, nil, i32(Control_Get.Labels)},
}
@(private)
TABLE_ROWS := [?]js.Accessor_Row{{"rows", node_get_list, nil, i32(List.Rows)}, {"tBodies", node_get_list, nil, i32(List.Bodies)}}
@(private)
SECTION_ROWS := [?]js.Accessor_Row{{"rows", node_get_list, nil, i32(List.Rows)}}
@(private)
ROW_ROWS := [?]js.Accessor_Row{{"cells", node_get_list, nil, i32(List.Cells)}}
@(private)
FRAME_ROWS := [?]js.Accessor_Row{{"contentDocument", frame_get, nil, 0}, {"contentWindow", frame_get, nil, 1}}
@(private)
DRAWING_METHODS := [?]js.Method{{"getSVGDocument", frame_get_drawing, 0}}
@(private)
OBJECT_ROWS := [?]js.Accessor_Row {
	{"form", control_get, nil, i32(Control_Get.Form)}, {"contentDocument", frame_get, nil, 0}, {"contentWindow", frame_get, nil, 1},
}
@(private)
OBJECT_METHODS := [?]js.Method {
	{"checkValidity", control_check_native, 0}, {"reportValidity", control_report_native, 0}, {"setCustomValidity", control_set_custom, 1},
	{"getSVGDocument", frame_get_drawing, 0},
}
@(private)
TEMPLATE_ROWS := [?]js.Accessor_Row{{"content", template_content, nil, 0}}

@(private)
LIST_METHODS := [?]js.Method{{"item", list_get_item, 1}, {"namedItem", list_named_item, 1}}
@(private)
LIST_ROWS := [?]js.Accessor_Row{{"length", list_get_length, nil, 0}}
@(private)
TOKENS_METHODS := [?]js.Method {
	{"add", tokens_add, 0}, {"contains", tokens_contains, 1}, {"item", tokens_item, 1}, {"remove", tokens_remove, 0}, {"replace", tokens_replace, 2},
	{"supports", tokens_supports, 1}, {"toString", tokens_to_string, 0}, {"toggle", tokens_toggle, 1},
}
@(private)
TOKENS_ROWS := [?]js.Accessor_Row{{"length", tokens_get, nil, 0}, {"value", tokens_get, tokens_set, 1}}
@(private)
ATTRS_METHODS := [?]js.Method {
	{"getNamedItem", attrs_get_named, 1}, {"getNamedItemNS", attrs_get_named_ns, 2}, {"item", attrs_item, 1}, {"removeNamedItem", attrs_remove_named, 1},
	{"removeNamedItemNS", attrs_remove_named_ns, 2}, {"setNamedItem", attrs_set_named, 1}, {"setNamedItemNS", attrs_set_named, 1},
}
@(private)
ATTRS_ROWS := [?]js.Accessor_Row{{"length", attrs_get_length, nil, 0}}

@(private)
ERROR_ROWS := [?]js.Accessor_Row{{"message", error_get, nil, 0}, {"name", error_get, nil, 1}, {"code", error_get, nil, 2}}
// https://webidl.spec.whatwg.org/#idl-DOMException. The place of each is its code - 1.
@(private)
ERROR_CONSTANTS := [?]js.Constant {
	{"INDEX_SIZE_ERR", 1}, {"DOMSTRING_SIZE_ERR", 2}, {"HIERARCHY_REQUEST_ERR", 3}, {"WRONG_DOCUMENT_ERR", 4}, {"INVALID_CHARACTER_ERR", 5},
	{"NO_DATA_ALLOWED_ERR", 6}, {"NO_MODIFICATION_ALLOWED_ERR", 7}, {"NOT_FOUND_ERR", 8}, {"NOT_SUPPORTED_ERR", 9}, {"INUSE_ATTRIBUTE_ERR", 10},
	{"INVALID_STATE_ERR", 11}, {"SYNTAX_ERR", 12}, {"INVALID_MODIFICATION_ERR", 13}, {"NAMESPACE_ERR", 14}, {"INVALID_ACCESS_ERR", 15},
	{"VALIDATION_ERR", 16}, {"TYPE_MISMATCH_ERR", 17}, {"SECURITY_ERR", 18}, {"NETWORK_ERR", 19}, {"ABORT_ERR", 20}, {"URL_MISMATCH_ERR", 21},
	{"QUOTA_EXCEEDED_ERR", 22}, {"TIMEOUT_ERR", 23}, {"INVALID_NODE_TYPE_ERR", 24}, {"DATA_CLONE_ERR", 25},
}
@(private, rodata)
ERROR_CODES := [?]string {
	"IndexSizeError", "", "HierarchyRequestError", "WrongDocumentError", "InvalidCharacterError", "", "NoModificationAllowedError", "NotFoundError",
	"NotSupportedError", "InUseAttributeError", "InvalidStateError", "SyntaxError", "InvalidModificationError", "NamespaceError", "InvalidAccessError",
	"", "TypeMismatchError", "SecurityError", "NetworkError", "AbortError", "URLMismatchError", "QuotaExceededError", "TimeoutError",
	"InvalidNodeTypeError", "DataCloneError",
}

@(private)
IMPLEMENTATION_METHODS := [?]js.Method{{"createDocument", implementation_create_document, 2}, {"createDocumentType", implementation_create_doctype, 3}, {"createHTMLDocument", implementation_create, 0}, {"hasFeature", always_true, 0}}
@(private)
PARSER_METHODS := [?]js.Method{{"parseFromString", parser_parse, 2}}
@(private)
WALKER_METHODS := [?]js.Method {
	{"firstChild", walker_first, 0}, {"lastChild", walker_last, 0}, {"nextNode", walker_on, 0}, {"nextSibling", walker_next, 0},
	{"parentNode", walker_parent, 0}, {"previousNode", walker_back, 0}, {"previousSibling", walker_before, 0},
}
@(private)
WALKER_ROWS := [?]js.Accessor_Row {
	{"root", walker_get, nil, 0}, {"whatToShow", walker_get, nil, 1}, {"filter", walker_get, nil, 2}, {"currentNode", walker_get, walker_set, 3},
}
@(private)
FILTER_CONSTANTS := [?]js.Constant {
	{"FILTER_ACCEPT", 1}, {"FILTER_REJECT", 2}, {"FILTER_SKIP", 3}, {"SHOW_ALL", -1}, {"SHOW_ELEMENT", 1}, {"SHOW_ATTRIBUTE", 2}, {"SHOW_TEXT", 4},
	{"SHOW_CDATA_SECTION", 8}, {"SHOW_ENTITY_REFERENCE", 16}, {"SHOW_ENTITY", 32}, {"SHOW_PROCESSING_INSTRUCTION", 64}, {"SHOW_COMMENT", 128},
	{"SHOW_DOCUMENT", 256}, {"SHOW_DOCUMENT_TYPE", 512}, {"SHOW_DOCUMENT_FRAGMENT", 1024}, {"SHOW_NOTATION", 2048},
}

@(private)
CONTROLLER_METHODS := [?]js.Method{{"abort", controller_abort, 0}}
@(private)
CONTROLLER_ROWS := [?]js.Accessor_Row{{"signal", controller_signal, nil, 0}}
@(private)
SIGNAL_METHODS := [?]js.Method{{"throwIfAborted", signal_throw, 0}}
@(private)
SIGNAL_STATICS := [?]js.Method{{"abort", signal_abort, 0}, {"any", signal_any, 1}, {"timeout", signal_timeout, 1}}
@(private)
SIGNAL_ROWS := [?]js.Accessor_Row{{"aborted", signal_get, nil, 0}, {"reason", signal_get, nil, 1}}
@(private)
MEDIA_METHODS := [?]js.Method{{"addListener", media_listen, 1}, {"removeListener", media_unlisten, 1}}
@(private)
MEDIA_ROWS := [?]js.Accessor_Row{{"matches", media_get, nil, 1}, {"media", media_get, nil, 0}}

@(private)
WINDOW_METHODS := [?]js.Method {
	{"clearInterval", window_clear_timer, 0}, {"clearTimeout", window_clear_timer, 0}, {"fetch", window_fetch, 1}, {"matchMedia", window_match_media, 1},
	{"queueMicrotask", window_queue_microtask, 1}, {"reportError", window_report, 1}, {"setInterval", window_set_interval, 1},
	{"setTimeout", window_set_timeout, 1}, {"requestAnimationFrame", window_request_frame, 1}, {"cancelAnimationFrame", window_clear_timer, 1},
	{"getComputedStyle", window_get_computed, 1}, {"scroll", window_scroll_to, 0}, {"scrollBy", window_scroll_by, 0}, {"scrollTo", window_scroll_to, 0},
	{"getSelection", document_get_selection, 0}, {"requestIdleCallback", window_request_idle, 1}, {"cancelIdleCallback", window_clear_timer, 1}, {"postMessage", window_post, 1},
}
@(private)
WINDOW_ROWS := [?]js.Accessor_Row {
	{"window", window_get, nil, i32(Window_Get.Self)}, {"self", window_get, window_replace, i32(Window_Get.Self)},
	{"frames", window_get, window_replace, i32(Window_Get.Self)}, {"parent", window_get, window_replace, i32(Window_Get.Parent)},
	{"top", window_get, nil, i32(Window_Get.Top)}, {"document", window_get, nil, i32(Window_Get.Document)},
	{"location", window_get, window_set_location, i32(Window_Get.Location)}, {"navigator", window_get, nil, i32(Window_Get.Navigator)},
	{"customElements", window_get, nil, i32(Window_Get.Customs)}, {"history", window_get, nil, i32(Window_Get.History)}, {"screen", window_get, window_replace, i32(Window_Get.Screen)},
	{"clientInformation", window_get, window_replace, i32(Window_Get.Navigator)}, {"opener", window_get, window_replace, i32(Window_Get.Null)},
	{"frameElement", window_get, nil, i32(Window_Get.Frame_Element)}, {"length", window_get, window_replace, i32(Window_Get.Length)},
	{"closed", window_get, nil, i32(Window_Get.Closed)}, {"event", window_get, window_replace, i32(Window_Get.Event)},
	{"scrollX", window_get_scroll, window_replace, 0}, {"scrollY", window_get_scroll, window_replace, 1},
	{"pageXOffset", window_get_scroll, window_replace, 0}, {"pageYOffset", window_get_scroll, window_replace, 1},
	{"isSecureContext", window_get, nil, i32(Window_Get.Secure)},
	{"innerWidth", window_get, window_replace, i32(Window_Get.Width)}, {"innerHeight", window_get, window_replace, i32(Window_Get.Height)},
	{"outerWidth", window_get, window_replace, i32(Window_Get.Width)}, {"outerHeight", window_get, window_replace, i32(Window_Get.Height)},
	{"devicePixelRatio", window_get, window_replace, i32(Window_Get.Ratio)}, {"performance", window_get, window_replace, i32(Window_Get.Performance)},
	{"origin", window_get, window_replace, i32(Window_Get.Origin)}, {"name", window_get, window_replace, i32(Window_Get.Name)},
	{"status", window_get, window_replace, i32(Window_Get.Empty)}, {"CSS", window_get, window_replace, i32(Window_Get.Css)},
	{"indexedDB", window_get_factory, nil, 0}, {"localStorage", window_get_storage, nil, 1}, {"sessionStorage", window_get_storage, nil, 0},
}
@(private)
SIGHT_METHODS := [?]js.Method{{"disconnect", sight_disconnect, 0}, {"observe", sight_observe, 1}, {"unobserve", sight_unobserve, 1}, {"takeRecords", sight_take, 0}}
@(private)
SIGHT_ROWS := [?]js.Accessor_Row{{"root", sight_get, nil, S_ROOT}, {"rootMargin", sight_get, nil, S_MARGIN}, {"thresholds", sight_get, nil, S_LIMITS}}
@(private)
OBSERVER_METHODS := [?]js.Method{{"disconnect", observer_disconnect, 0}, {"observe", observer_observe, 1}, {"takeRecords", observer_take, 0}}
@(private)
HEADERS_METHODS := [?]js.Method {
	{"append", headers_append, 2}, {"delete", headers_delete, 1}, {"entries", headers_entries, 0}, {"forEach", headers_each, 1}, {"get", headers_get, 1},
	{"has", headers_has, 1}, {"keys", headers_keys, 0}, {"set", headers_set, 2}, {"values", headers_values, 0},
}
@(private)
FORM_DATA_METHODS := [?]js.Method {
	{"append", form_append, 2}, {"delete", form_delete, 1}, {"entries", form_entries, 0}, {"forEach", form_each, 1}, {"get", form_get, 1},
	{"getAll", form_get_all, 1}, {"has", form_has, 1}, {"keys", form_keys, 0}, {"set", form_set, 2}, {"values", form_values, 0},
}
@(private)
BLOB_METHODS := [?]js.Method{{"arrayBuffer", blob_buffer, 0}, {"bytes", blob_view, 0}, {"slice", blob_slice, 0}, {"stream", blob_stream, 0}, {"text", blob_text, 0}}
@(private)
SUBTLE_METHODS := [?]js.Method {
	{"digest", subtle_digest, 2}, {"encrypt", subtle_encrypt, 3}, {"decrypt", subtle_decrypt, 3}, {"sign", subtle_sign, 3}, {"verify", subtle_verify, 4},
	{"generateKey", subtle_generate, 3}, {"importKey", subtle_import, 5}, {"exportKey", subtle_export, 2},
	{"wrapKey", subtle_wrap, 4}, {"unwrapKey", subtle_unwrap, 7},
	{"deriveBits", subtle_derive_bits, 2}, {"deriveKey", subtle_derive_key, 5},
	{"encapsulateKey", subtle_encapsulate_key, 5}, {"encapsulateBits", subtle_encapsulate_bits, 2},
	{"decapsulateKey", subtle_decapsulate_key, 6}, {"decapsulateBits", subtle_decapsulate_bits, 3},
}
@(private)
KEY_ROWS := [?]js.Accessor_Row {
	{"type", crypto_key_get, nil, i32(Key_Get.Type)}, {"extractable", crypto_key_get, nil, i32(Key_Get.Exports)},
	{"algorithm", crypto_key_get, nil, i32(Key_Get.Algorithm)}, {"usages", crypto_key_get, nil, i32(Key_Get.Uses)},
}
@(private)
BLOB_ROWS := [?]js.Accessor_Row{{"size", blob_get, nil, i32(Blob_Get.Size)}, {"type", blob_get, nil, i32(Blob_Get.Type)}}
@(private)
FILE_ROWS := [?]js.Accessor_Row {
	{"name", blob_get, nil, i32(Blob_Get.Name)}, {"lastModified", blob_get, nil, i32(Blob_Get.Time)}, {"webkitRelativePath", blob_get, nil, i32(Blob_Get.Folder)},
}
@(private)
REQUEST_METHODS := [?]js.Method {
	{"arrayBuffer", body_buffer, 0}, {"blob", body_blob, 0}, {"bytes", body_view, 0}, {"clone", request_clone, 0}, {"json", body_json, 0}, {"text", body_text, 0},
}
@(private)
REQUEST_ROWS := [?]js.Accessor_Row {
	{"body", request_get, nil, B_BODY}, {"duplex", request_get, nil, -1},
	{"bodyUsed", request_get, nil, B_USED}, {"headers", request_get, nil, B_HEADERS}, {"url", request_get, nil, R_URL}, {"method", request_get, nil, R_METHOD},
	{"mode", request_get, nil, R_MODE}, {"credentials", request_get, nil, R_CREDENTIALS}, {"redirect", request_get, nil, R_REDIRECT},
	{"cache", request_get, nil, R_CACHE}, {"signal", request_get, nil, R_SIGNAL},
}
@(private)
RESPONSE_METHODS := [?]js.Method {
	{"arrayBuffer", body_buffer, 0}, {"blob", body_blob, 0}, {"bytes", body_view, 0}, {"clone", response_clone, 0}, {"json", body_json, 0}, {"text", body_text, 0},
}
@(private)
RESPONSE_STATICS := [?]js.Method{{"error", response_error, 0}, {"json", response_json, 1}}
@(private)
RESPONSE_ROWS := [?]js.Accessor_Row {
	{"body", response_get, nil, B_BODY},
	{"bodyUsed", response_get, nil, B_USED}, {"headers", response_get, nil, B_HEADERS}, {"ok", response_get, nil, -1}, {"redirected", response_get, nil, S_MOVED},
	{"status", response_get, nil, S_STATUS}, {"statusText", response_get, nil, S_TEXT}, {"type", response_get, nil, S_TYPE}, {"url", response_get, nil, S_URL},
}
@(private)
READABLE_METHODS := [?]js.Method {
	{"cancel", readable_cancel_native, 0}, {"getReader", readable_get_reader, 0}, {"pipeThrough", readable_pipe_through, 1},
	{"pipeTo", readable_pipe_to, 1}, {"tee", readable_tee_native, 0}, {"values", readable_values, 0},
}
@(private)
READABLE_STATICS := [?]js.Method{{"from", readable_from, 1}}
@(private)
READABLE_ROWS := [?]js.Accessor_Row{{"locked", readable_locked, nil, 0}}
@(private)
READER_METHODS := [?]js.Method{{"cancel", reader_cancel, 0}, {"read", reader_read_native, 0}, {"releaseLock", reader_release_native, 0}}
@(private)
READER_ROWS := [?]js.Accessor_Row{{"closed", reader_closed, nil, 0}}
@(private)
SOURCE_METHODS := [?]js.Method{{"close", source_close_native, 0}, {"enqueue", source_enqueue_native, 0}, {"error", source_error_native, 0}}
@(private)
SOURCE_ROWS := [?]js.Accessor_Row{{"desiredSize", source_get_desired, nil, 0}}
@(private)
READABLE_ITERATOR_METHODS := [?]js.Method{{"next", iterator_next_native, 0}, {"return", iterator_return_native, 1}}
@(private)
COUNT_STRATEGY_ROWS := [?]js.Accessor_Row{{"highWaterMark", strategy_get, nil, 0}, {"size", strategy_get, nil, 1}}
@(private)
BYTE_STRATEGY_ROWS := [?]js.Accessor_Row{{"highWaterMark", strategy_get, nil, 0}, {"size", strategy_get, nil, 2}}
@(private)
WRITABLE_METHODS := [?]js.Method{{"abort", writable_abort_native, 0}, {"close", writable_close_native, 0}, {"getWriter", writable_get_writer, 0}}
@(private)
WRITABLE_ROWS := [?]js.Accessor_Row{{"locked", writable_locked, nil, 0}}
@(private)
WRITER_METHODS := [?]js.Method{{"abort", writer_abort, 0}, {"close", writer_close, 0}, {"releaseLock", writer_release_native, 0}, {"write", writer_write_native, 0}}
@(private)
WRITER_ROWS := [?]js.Accessor_Row{{"closed", writer_get, nil, WW_CLOSED}, {"desiredSize", writer_get_desired, nil, 0}, {"ready", writer_get, nil, WW_READY}}
@(private)
SINK_METHODS := [?]js.Method{{"error", sink_error_native, 0}}
@(private)
SINK_ROWS := [?]js.Accessor_Row{{"signal", sink_get_signal, nil, 0}}
@(private)
TRANSFORM_ROWS := [?]js.Accessor_Row{{"readable", transform_get, nil, TS_READABLE}, {"writable", transform_get, nil, TS_WRITABLE}}
@(private)
TRANSFORM_METHODS := [?]js.Method{{"enqueue", transform_enqueue_native, 0}, {"error", transform_error_native, 0}, {"terminate", transform_terminate, 0}}
@(private)
TRANSFORM_CONTROLLER_ROWS := [?]js.Accessor_Row{{"desiredSize", transform_get_desired, nil, 0}}
@(private)
TEXT_STREAM_ROWS := [?]js.Accessor_Row { // a TextEncoderStream has the first three
	{"readable", transform_get, nil, TS_READABLE}, {"writable", transform_get, nil, TS_WRITABLE}, {"encoding", text_stream_get, nil, 0},
	{"fatal", text_stream_get, nil, 1}, {"ignoreBOM", text_stream_get, nil, 2},
}
@(private)
XHR_METHODS := [?]js.Method {
	{"abort", xhr_abort, 0}, {"getAllResponseHeaders", xhr_get_headers, 0}, {"getResponseHeader", xhr_get_header, 1}, {"open", xhr_open, 2},
	{"overrideMimeType", xhr_mime, 1}, {"send", xhr_send, 0}, {"setRequestHeader", xhr_set_header, 2},
}
@(private)
XHR_ROWS := [?]js.Accessor_Row {
	{"readyState", xhr_get, nil, X_STATE}, {"response", xhr_get_response, nil, 0}, {"responseText", xhr_get_text, nil, 0},
	{"responseType", xhr_get, xhr_set, X_TYPE}, {"responseURL", xhr_get, nil, X_FINAL}, {"responseXML", xhr_get_xml, nil, 0}, {"status", xhr_get, nil, X_STATUS},
	{"statusText", xhr_get_words, nil, 0}, {"timeout", xhr_get, xhr_set, X_TIMEOUT}, {"upload", xhr_get, nil, X_UPLOAD}, {"withCredentials", xhr_get, xhr_set, X_WITH},
}
@(private)
XHR_CONSTANTS := [?]js.Constant{{"UNSENT", 0}, {"OPENED", 1}, {"HEADERS_RECEIVED", 2}, {"LOADING", 3}, {"DONE", 4}}
@(private)
HISTORY_METHODS := [?]js.Method{{"back", history_back, 0}, {"forward", history_forward, 0}, {"go", history_go, 0}, {"pushState", history_push, 2}, {"replaceState", history_replace, 2}}
@(private)
HISTORY_ROWS := [?]js.Accessor_Row{{"length", history_get, nil, 0}, {"state", history_get, nil, 1}, {"scrollRestoration", history_get, history_set_scroll, 2}}
@(private)
PERFORMANCE_METHODS := [?]js.Method {
	{"clearMarks", performance_clear_marks, 0}, {"clearMeasures", performance_clear_measures, 0}, {"getEntries", performance_entries, 0},
	{"getEntriesByName", performance_by_name, 1}, {"getEntriesByType", performance_by_type, 1}, {"mark", performance_mark, 1}, {"measure", performance_measure, 1},
	{"now", performance_now, 0},
}
@(private)
PERFORMANCE_ROWS := [?]js.Accessor_Row{{"navigation", performance_get, nil, 2}, {"timeOrigin", performance_get, nil, 0}, {"timing", performance_get, nil, 1}}
@(private)
CHANNEL_ROWS := [?]js.Accessor_Row{{"port1", channel_get, nil, 0}, {"port2", channel_get, nil, 1}}
@(private)
PORT_METHODS := [?]js.Method{{"close", port_close, 0}, {"postMessage", port_post, 1}, {"start", port_start, 0}}
@(private)
NAVIGATOR_METHODS := [?]js.Method{{"sendBeacon", navigator_beacon, 1}}

@(private)
STORAGE_METHODS := [?]js.Method {
	{"clear", storage_clear, 0}, {"getItem", storage_get_item, 1}, {"key", storage_get_key, 1}, {"removeItem", storage_remove_item, 1},
	{"setItem", storage_set_item, 2},
}
@(private)
STORAGE_ROWS := [?]js.Accessor_Row{{"length", storage_length, nil, 0}}

@(private)
LOCATION_METHODS := [?]js.Method{{"assign", location_go, 1}, {"reload", location_reload, 0}, {"replace", location_go, 1}, {"toString", location_text, 0}}
@(private)
LOCATION_ROWS := [?]js.Accessor_Row {
	{"href", location_get, location_go, 0}, {"protocol", location_get, nil, 1}, {"host", location_get, nil, 2}, {"hostname", location_get, nil, 3},
	{"port", location_get, nil, 4}, {"pathname", location_get, nil, 5}, {"search", location_get, nil, 6}, {"hash", location_get, nil, 7},
	{"origin", location_get, nil, 8},
}
@(private)
NAVIGATOR_ROWS := [?]js.Accessor_Row {
	{"userAgent", navigator_get, nil, 0}, {"language", navigator_get, nil, 1}, {"languages", navigator_get, nil, 2}, {"appName", navigator_get, nil, 3},
	{"appCodeName", navigator_get, nil, 4}, {"product", navigator_get, nil, 5}, {"appVersion", navigator_get, nil, 6}, {"onLine", navigator_get, nil, 7},
	{"cookieEnabled", navigator_get, nil, 12}, {"webdriver", navigator_get, nil, 8}, {"hardwareConcurrency", navigator_get, nil, 9},
	{"maxTouchPoints", navigator_get, nil, 10}, {"platform", navigator_get, nil, 11}, {"vendor", navigator_get, nil, 13}, {"productSub", navigator_get, nil, 14},
}

@(private)
EVENT_METHODS := [?]js.Method {
	{"composedPath", event_path, 0}, {"initEvent", event_init, 1}, {"preventDefault", event_prevent, 0},
	{"stopImmediatePropagation", event_stop_now, 0}, {"stopPropagation", event_stop, 0},
}
@(private)
EVENT_MORE_METHODS := [?]js.Method {
	{"initCustomEvent", event_init_more, 1}, {"initUIEvent", event_init_more, 1}, {"initMouseEvent", event_init_more, 1},
	{"initKeyboardEvent", event_init_more, 1},
}
@(private)
EVENT_ROWS := [?]js.Accessor_Row {
	{"type", event_get, nil, i32(Event_Get.Type)}, {"target", event_get, nil, i32(Event_Get.Target)}, {"srcElement", event_get, nil, i32(Event_Get.Target)},
	{"currentTarget", event_get, nil, i32(Event_Get.Current)}, {"eventPhase", event_get, nil, i32(Event_Get.Phase)},
	{"bubbles", event_get, nil, i32(Event_Get.Bubbles)}, {"cancelable", event_get, nil, i32(Event_Get.Cancelable)},
	{"composed", event_get, nil, i32(Event_Get.Composed)}, {"isTrusted", event_get, nil, i32(Event_Get.Trusted)},
	{"defaultPrevented", event_get, nil, i32(Event_Get.Prevented)}, {"returnValue", event_get, event_set, i32(Event_Get.Return)},
	{"timeStamp", event_get, nil, i32(Event_Get.Time)}, {"cancelBubble", event_get, event_set, i32(Event_Get.Cancel_Bubble)},
}
@(private)
EVENT_CONSTANTS := [?]js.Constant{{"NONE", 0}, {"CAPTURING_PHASE", 1}, {"AT_TARGET", 2}, {"BUBBLING_PHASE", 3}}

// -- What has no better place --

@(private)
doctype_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	d, id := this_node(vm, this) or_return
	if doc(d).nodes[id].kind != .Doctype {
		return js.UNDEFINED, js.throw_type(vm, "Illegal invocation")
	}
	public, system := html.pair_of(doc(d), id)
	return text_value(vm, public if what == 0 else system)
}

@(private)
error_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	_, h := this_record(vm, this, .Error) or_return
	if what < 2 {
		return slot(h, int(what))^, true
	}
	buffer: [64]u8
	name := js.string_text(js.as_string(slot(h, 1)^), buffer[:])
	for one, i in ERROR_CODES {
		if one != "" && one == name {
			return js.int_value(i32(i + 1)), true
		}
	}
	return js.int_value(0), true
}

@(private)
error_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	values := [2]Value{vm.names[.Empty], js.UNDEFINED}
	for &v, i in values {
		if js.arg(args, i) != js.UNDEFINED {
			s := arg_string(vm, args, i) or_return
			v = js.string_value(s)
		} else if i == 1 {
			v = text_value(vm, "Error") or_return
		}
	}
	h := record_on(of(vm), proto, .Error, &RECORD_CLASS, ..values[:]) or_return
	return js.object_value(h), true
}

@(private)
element_click :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	if html.control_of(doc(d), id) != .None && html.is_disabled(doc(d), id) {
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, click_make(d, id)
}

@(private)
link_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return option_get(vm, this, "href")
}

@(private)
location_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_record(vm, this, .Location) or_return
	return text_value(vm, location_address(d, this) or_return)
}