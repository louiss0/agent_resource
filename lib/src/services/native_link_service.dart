// The native directory-link implementation lives in the shared layer so the
// lifecycle store modules never import the service layer. This compatibility
// forwarder keeps every existing service consumer and test import unchanged.
export '../shared/native_links.dart';
