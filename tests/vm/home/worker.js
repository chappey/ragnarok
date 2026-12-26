importScripts('worker_helper.js');
self.onmessage = async e => {
	if (e.data === 'fetch') {
		var answer = await fetch('worker_helper.js');
		postMessage({status: answer.status, fine: (await answer.text()).includes('multiply')});
	} else if (e.data.big) {
		postMessage({});
	} else {
		postMessage({answer: multiply(e.data.a, e.data.b), from: 'helper'});
	}
};
